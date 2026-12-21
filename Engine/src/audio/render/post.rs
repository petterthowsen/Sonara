//! Per-file options applied after a render (spec 061): Normalize, Mono and Trim silence.
//!
//! Normalize needs the peak of the whole file and trimming its first and last sounding frame, so
//! a render with any option on writes a stereo 32-bit float intermediate, and `finalize` reads it
//! twice: once to measure, once to write the final file (downmix, trim, gain, target format) in
//! chunks. Memory stays bounded however long the file is.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use super::wav::{FloatReader, WavOutput};
use super::WavFormat;

/// Lowest normalize target, in dBFS.
pub const MIN_NORMALIZE_DB: f32 = -24.0;
/// Highest normalize target, in dBFS.
pub const MAX_NORMALIZE_DB: f32 = 0.0;
/// Trim silence: samples at or below this level (−60 dBFS) count as silence.
pub const TRIM_LEVEL: f32 = 0.001;
/// Trim silence keeps this much before the first sounding sample.
pub const TRIM_LEAD_SECONDS: f64 = 0.001;
/// Trim silence keeps this much after the last sounding sample.
pub const TRIM_TAIL_SECONDS: f64 = 0.010;
/// Frames per chunk in both passes.
const CHUNK_FRAMES: usize = 8192;
/// Error text of a finalize stopped by the cancel flag.
pub const CANCELLED: &str = "cancelled";

/// What to do to each file of a render once it is complete.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct PostOptions {
    /// Scale so the file's sample peak reaches this many dBFS. Silent files are left as they are.
    pub normalize_db: Option<f32>,
    /// One channel holding `(L + R) / 2`.
    pub mono: bool,
    /// Drop leading and trailing audio at or below `TRIM_LEVEL`, keeping the lead and tail margins.
    pub trim_silence: bool,
}

impl PostOptions {
    /// True when the files are written as rendered.
    pub fn is_noop(&self) -> bool {
        self.normalize_db.is_none() && !self.mono && !self.trim_silence
    }
}

/// A file that is removed when this is dropped, unless it was `keep`-ed or renamed.
pub struct PartFile(Option<PathBuf>);

impl PartFile {
    pub fn new(path: PathBuf) -> Self {
        Self(Some(path))
    }

    pub fn path(&self) -> &Path {
        self.0.as_deref().expect("part file already handed on")
    }

    /// Move the file to `path`, replacing any file there.
    pub fn rename_to(mut self, path: &Path) -> Result<PathBuf, String> {
        let part = self.0.take().expect("part file already handed on");
        std::fs::rename(&part, path).map_err(|e| {
            let _ = std::fs::remove_file(&part);
            format!("can't move the render to {}: {}", path.display(), e)
        })?;
        Ok(path.to_path_buf())
    }
}

impl Drop for PartFile {
    fn drop(&mut self) {
        if let Some(path) = self.0.take() {
            let _ = std::fs::remove_file(path);
        }
    }
}

/// Apply `options` to the stereo float intermediate `part` and write the final file to
/// `final_path` in `format`. The intermediate is removed whatever happens; on error or cancel no
/// file is left at `final_path` (or its `.part`).
pub fn finalize(
    part: &Path,
    final_path: &Path,
    format: WavFormat,
    sample_rate: u32,
    options: &PostOptions,
    cancel: &AtomicBool,
) -> Result<PathBuf, String> {
    let input = PartFile::new(part.to_path_buf());
    let output = write_final(
        input.path(),
        final_path,
        format,
        sample_rate,
        options,
        cancel,
    )?;
    drop(input);
    output.rename_to(final_path)
}

/// The measuring pass's findings.
struct Measure {
    /// Sample peak of the output signal (after a downmix).
    peak: f32,
    /// First and last frame above `TRIM_LEVEL`, if any.
    sounding: Option<(u64, u64)>,
}

/// One output frame's samples from an interleaved stereo frame.
fn out_frame(l: f32, r: f32, mono: bool) -> [f32; 2] {
    if mono {
        let m = (l + r) * 0.5;
        [m, m]
    } else {
        [l, r]
    }
}

fn check(cancel: &AtomicBool) -> Result<(), String> {
    if cancel.load(Ordering::Acquire) {
        Err(CANCELLED.to_string())
    } else {
        Ok(())
    }
}

fn measure(reader: &mut FloatReader, mono: bool, cancel: &AtomicBool) -> Result<Measure, String> {
    let mut buf = Vec::with_capacity(CHUNK_FRAMES * 2);
    let mut peak = 0.0f32;
    let mut first = None;
    let mut last = 0u64;
    let mut frame = 0u64;
    loop {
        check(cancel)?;
        let frames = reader.read(&mut buf, CHUNK_FRAMES)?;
        if frames == 0 {
            break;
        }
        for pair in buf.chunks_exact(2) {
            let [a, b] = out_frame(pair[0], pair[1], mono);
            let level = a.abs().max(b.abs());
            peak = peak.max(level);
            if level > TRIM_LEVEL {
                first.get_or_insert(frame);
                last = frame;
            }
            frame += 1;
        }
    }
    Ok(Measure {
        peak,
        sounding: first.map(|first| (first, last)),
    })
}

/// Measure, then write the processed file to `final_path`'s `.part`. Returns that part file,
/// complete but not yet renamed, so a render with several files can rename them all at the end.
pub fn write_final(
    part: &Path,
    final_path: &Path,
    format: WavFormat,
    sample_rate: u32,
    options: &PostOptions,
    cancel: &AtomicBool,
) -> Result<PartFile, String> {
    let mut reader = FloatReader::open(part)?;
    let total = reader.frames();
    let found = measure(&mut reader, options.mono, cancel)?;

    // The frames to keep, [start, end).
    let (start, end) = match (options.trim_silence, found.sounding) {
        (true, Some((first, last))) => {
            let lead = (TRIM_LEAD_SECONDS * sample_rate as f64).round() as u64;
            let tail = (TRIM_TAIL_SECONDS * sample_rate as f64).round() as u64;
            (first.saturating_sub(lead), (last + 1 + tail).min(total))
        }
        // Nothing above the trim level: a silent file is left as it is, like Normalize does.
        _ => (0, total),
    };
    let gain = match options.normalize_db {
        Some(db) if found.peak > 0.0 => 10f32.powf(db / 20.0) / found.peak,
        _ => 1.0,
    };

    let channels = if options.mono { 1 } else { 2 };
    let mut output = WavOutput::create(final_path, sample_rate, format, channels)?;
    reader.seek(start)?;
    let mut buf = Vec::with_capacity(CHUNK_FRAMES * 2);
    let mut out = Vec::with_capacity(CHUNK_FRAMES * 2);
    let mut position = start;
    while position < end {
        check(cancel)?;
        let want = (end - position).min(CHUNK_FRAMES as u64) as usize;
        let frames = reader.read(&mut buf, want)?;
        if frames == 0 {
            break;
        }
        out.clear();
        for pair in buf.chunks_exact(2) {
            let [a, b] = out_frame(pair[0], pair[1], options.mono);
            out.push(a * gain);
            if !options.mono {
                out.push(b * gain);
            }
        }
        output.write(&out)?;
        position += frames as u64;
    }
    // Dropping `output` on an error above removes its `.part`.
    Ok(PartFile::new(output.finish_unrenamed()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    const SR: u32 = 48_000;

    /// Write `frames` (interleaved stereo) as an intermediate and return its part path.
    fn intermediate(dir: &Path, name: &str, frames: &[f32]) -> PathBuf {
        let mut out = WavOutput::create_intermediate(&dir.join(name), SR).unwrap();
        out.write(frames).unwrap();
        out.finish_unrenamed().unwrap()
    }

    fn run(dir: &Path, frames: &[f32], format: WavFormat, options: PostOptions) -> PathBuf {
        let part = intermediate(dir, "out.wav", frames);
        let cancel = AtomicBool::new(false);
        let path = finalize(&part, &dir.join("out.wav"), format, SR, &options, &cancel).unwrap();
        assert!(!part.exists(), "the intermediate is removed");
        path
    }

    fn read(path: &Path) -> (hound::WavSpec, Vec<f32>) {
        let mut reader = hound::WavReader::open(path).unwrap();
        let spec = reader.spec();
        let samples = match spec.sample_format {
            hound::SampleFormat::Float => reader.samples::<f32>().map(Result::unwrap).collect(),
            hound::SampleFormat::Int => {
                let scale = (1i64 << (spec.bits_per_sample - 1)) as f32 - 1.0;
                reader
                    .samples::<i32>()
                    .map(|s| s.unwrap() as f32 / scale)
                    .collect()
            }
        };
        (spec, samples)
    }

    fn db(level: f32) -> f32 {
        20.0 * level.log10()
    }

    fn sine(frames: usize, amplitude: f32) -> Vec<f32> {
        (0..frames)
            .flat_map(|i| {
                let s = amplitude * (i as f32 * 0.05).sin();
                [s, s]
            })
            .collect()
    }

    #[test]
    fn normalize_reaches_the_target() {
        let dir = tempfile::tempdir().unwrap();
        let amplitude = 10f32.powf(-12.0 / 20.0);
        let options = PostOptions {
            normalize_db: Some(-1.0),
            ..Default::default()
        };
        let (_, samples) = read(&run(
            dir.path(),
            &sine(4800, amplitude),
            WavFormat::Float32,
            options,
        ));
        let peak = samples.iter().fold(0.0f32, |p, s| p.max(s.abs()));
        assert!((db(peak) + 1.0).abs() < 0.05, "peak {} dBFS", db(peak));
    }

    #[test]
    fn silent_file_is_not_normalized() {
        let dir = tempfile::tempdir().unwrap();
        let options = PostOptions {
            normalize_db: Some(0.0),
            trim_silence: true,
            ..Default::default()
        };
        let (_, samples) = read(&run(
            dir.path(),
            &vec![0.0; 2000],
            WavFormat::Float32,
            options,
        ));
        assert_eq!(samples.len(), 2000, "kept whole");
        assert!(samples.iter().all(|&s| s == 0.0));
    }

    #[test]
    fn mono_averages_the_channels() {
        let dir = tempfile::tempdir().unwrap();
        let frames: Vec<f32> = (0..100).flat_map(|_| [1.0, 0.0]).collect();
        let options = PostOptions {
            mono: true,
            ..Default::default()
        };
        let (spec, samples) = read(&run(dir.path(), &frames, WavFormat::Float32, options));
        assert_eq!(spec.channels, 1);
        assert_eq!(samples.len(), 100);
        assert!(samples.iter().all(|&s| s == 0.5));
    }

    #[test]
    fn trim_silence_keeps_the_margins() {
        let dir = tempfile::tempdir().unwrap();
        let ms = |n: usize| n * SR as usize / 1000;
        let mut frames = vec![0.0; ms(100) * 2];
        frames.extend(sine(ms(200), 0.5));
        frames.extend(vec![0.0; ms(300) * 2]);
        let options = PostOptions {
            trim_silence: true,
            ..Default::default()
        };
        let (_, samples) = read(&run(dir.path(), &frames, WavFormat::Float32, options));
        let seconds = samples.len() as f64 / 2.0 / SR as f64;
        assert!((seconds - 0.211).abs() < 0.001, "{seconds} s");
        // The lead margin is silence, the tone follows.
        assert_eq!(samples[0], 0.0);
        assert!(samples.iter().any(|s| s.abs() > 0.4));
    }

    #[test]
    fn options_combine_and_keep_the_bit_depth() {
        let dir = tempfile::tempdir().unwrap();
        let mut frames = vec![0.0; 9600];
        // Left only, so the mono downmix halves it: −6 dBFS peak before normalizing.
        frames.extend((0..4800).flat_map(|i| [(i as f32 * 0.05).sin(), 0.0]));
        frames.extend(vec![0.0; 9600]);
        let options = PostOptions {
            normalize_db: Some(-3.0),
            mono: true,
            trim_silence: true,
        };
        let (spec, samples) = read(&run(dir.path(), &frames, WavFormat::Int24, options));
        assert_eq!(spec.channels, 1);
        assert_eq!(spec.bits_per_sample, 24);
        assert_eq!(spec.sample_format, hound::SampleFormat::Int);
        let peak = samples.iter().fold(0.0f32, |p, s| p.max(s.abs()));
        assert!((db(peak) + 3.0).abs() < 0.05, "peak {} dBFS", db(peak));
        let expected = 4800 + 48 + 480;
        assert!(
            samples.len().abs_diff(expected) <= 2,
            "{} frames",
            samples.len()
        );
    }

    #[test]
    fn finalize_cleans_up_on_cancel() {
        let dir = tempfile::tempdir().unwrap();
        let part = intermediate(dir.path(), "out.wav", &sine(20_000, 0.5));
        let cancel = AtomicBool::new(true);
        let options = PostOptions {
            mono: true,
            ..Default::default()
        };
        let path = dir.path().join("out.wav");
        let error = finalize(&part, &path, WavFormat::Int16, SR, &options, &cancel).unwrap_err();
        assert_eq!(error, CANCELLED);
        assert!(!part.exists());
        assert!(!path.exists());
        assert!(!dir.path().join("out.wav.part").exists());
    }
}
