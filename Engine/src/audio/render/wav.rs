//! WAV files for renders, written to a `.part` file and renamed when complete, so a failed or
//! cancelled render never leaves a truncated file at the requested path.

use hound::{SampleFormat, WavReader, WavSpec, WavWriter};
use std::fs::File;
use std::io::{BufReader, BufWriter};
use std::path::{Path, PathBuf};

use super::WavFormat;

/// One WAV file being written (stereo, or mono after a downmix). Dropping it unfinished deletes
/// the partial file.
pub struct WavOutput {
    path: PathBuf,
    part_path: PathBuf,
    format: WavFormat,
    writer: Option<WavWriter<BufWriter<File>>>,
}

/// `<path><suffix>`.
fn with_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    PathBuf::from(name)
}

impl WavOutput {
    /// Create `<path>.part` (and missing parent directories) for a file of `channels` (1 or 2)
    /// at `sample_rate`.
    pub fn create(
        path: &Path,
        sample_rate: u32,
        format: WavFormat,
        channels: u16,
    ) -> Result<Self, String> {
        Self::create_at(
            path,
            with_suffix(path, ".part"),
            sample_rate,
            format,
            channels,
        )
    }

    /// A stereo 32-bit float file at `<path>.render.part`, for a render whose files get a
    /// second pass (`post::finalize`). Hand it on with `finish_unrenamed`.
    pub fn create_intermediate(path: &Path, sample_rate: u32) -> Result<Self, String> {
        Self::create_at(
            path,
            with_suffix(path, ".render.part"),
            sample_rate,
            WavFormat::Float32,
            2,
        )
    }

    fn create_at(
        path: &Path,
        part_path: PathBuf,
        sample_rate: u32,
        format: WavFormat,
        channels: u16,
    ) -> Result<Self, String> {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("can't create {}: {}", parent.display(), e))?;
        }
        let (bits_per_sample, sample_format) = match format {
            WavFormat::Int16 => (16, SampleFormat::Int),
            WavFormat::Int24 => (24, SampleFormat::Int),
            WavFormat::Float32 => (32, SampleFormat::Float),
        };
        let spec = WavSpec {
            channels,
            sample_rate,
            bits_per_sample,
            sample_format,
        };
        let writer = WavWriter::create(&part_path, spec)
            .map_err(|e| format!("can't write {}: {}", part_path.display(), e))?;
        Ok(Self {
            path: path.to_path_buf(),
            part_path,
            format,
            writer: Some(writer),
        })
    }

    /// Append interleaved frames (as many samples per frame as the file has channels).
    pub fn write(&mut self, interleaved: &[f32]) -> Result<(), String> {
        let Some(writer) = self.writer.as_mut() else {
            return Err("output already finished".to_string());
        };
        let result = match self.format {
            WavFormat::Float32 => interleaved.iter().try_for_each(|&s| writer.write_sample(s)),
            WavFormat::Int16 => interleaved.iter().try_for_each(|&s| {
                writer.write_sample((s.clamp(-1.0, 1.0) * 32_767.0).round() as i16)
            }),
            WavFormat::Int24 => interleaved.iter().try_for_each(|&s| {
                writer.write_sample((s.clamp(-1.0, 1.0) * 8_388_607.0).round() as i32)
            }),
        };
        result.map_err(|e| format!("can't write {}: {}", self.part_path.display(), e))
    }

    /// Finish the file and move it to its final path, replacing any file there.
    pub fn finish(mut self) -> Result<PathBuf, String> {
        let writer = self.writer.take().expect("finish is only called once");
        writer
            .finalize()
            .map_err(|e| format!("can't finish {}: {}", self.part_path.display(), e))?;
        std::fs::rename(&self.part_path, &self.path).map_err(|e| {
            let _ = std::fs::remove_file(&self.part_path);
            format!("can't move the render to {}: {}", self.path.display(), e)
        })?;
        Ok(std::mem::take(&mut self.path))
    }

    /// Finish the file but leave it at its `.part` path, which is returned; the caller now owns
    /// (and must remove) it.
    pub fn finish_unrenamed(mut self) -> Result<PathBuf, String> {
        let writer = self.writer.take().expect("finish is only called once");
        let part_path = std::mem::take(&mut self.part_path);
        writer.finalize().map_err(|e| {
            let _ = std::fs::remove_file(&part_path);
            format!("can't finish {}: {}", part_path.display(), e)
        })?;
        Ok(part_path)
    }
}

/// Reads back a stereo 32-bit float intermediate written by `WavOutput::create_intermediate`.
pub struct FloatReader {
    reader: WavReader<BufReader<File>>,
}

impl FloatReader {
    pub fn open(path: &Path) -> Result<Self, String> {
        let reader =
            WavReader::open(path).map_err(|e| format!("can't read {}: {}", path.display(), e))?;
        let spec = reader.spec();
        if spec.channels != 2 || spec.sample_format != SampleFormat::Float {
            return Err(format!(
                "{} isn't a stereo float render ({} channels, {:?})",
                path.display(),
                spec.channels,
                spec.sample_format
            ));
        }
        Ok(Self { reader })
    }

    /// Frames in the file.
    pub fn frames(&self) -> u64 {
        self.reader.duration() as u64
    }

    /// Move to `frame`.
    pub fn seek(&mut self, frame: u64) -> Result<(), String> {
        self.reader
            .seek(frame as u32)
            .map_err(|e| format!("can't seek the render: {}", e))
    }

    /// Fill `interleaved` with up to `max_frames` frames from the current position; returns the
    /// frames read (0 at the end).
    pub fn read(&mut self, interleaved: &mut Vec<f32>, max_frames: usize) -> Result<usize, String> {
        interleaved.clear();
        for sample in self.reader.samples::<f32>().take(max_frames * 2) {
            interleaved.push(sample.map_err(|e| format!("can't read the render: {}", e))?);
        }
        Ok(interleaved.len() / 2)
    }
}

impl Drop for WavOutput {
    fn drop(&mut self) {
        if let Some(writer) = self.writer.take() {
            drop(writer);
            let _ = std::fs::remove_file(&self.part_path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_and_renames_or_cleans_up() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sub/out.wav");

        let mut out = WavOutput::create(&path, 48_000, WavFormat::Int16, 2).unwrap();
        out.write(&[0.5, -0.5, 2.0, -2.0]).unwrap();
        assert_eq!(out.finish().unwrap(), path);
        let samples: Vec<i16> = hound::WavReader::open(&path)
            .unwrap()
            .samples::<i16>()
            .map(Result::unwrap)
            .collect();
        assert_eq!(samples, vec![16_384, -16_384, 32_767, -32_767]);

        let dropped = dir.path().join("dropped.wav");
        let mut out = WavOutput::create(&dropped, 48_000, WavFormat::Float32, 2).unwrap();
        out.write(&[0.1, 0.1]).unwrap();
        drop(out);
        assert!(!dropped.exists());
        assert!(!dir.path().join("dropped.wav.part").exists());

        // An intermediate stays at its own part path for a second pass.
        let staged = dir.path().join("staged.wav");
        let mut out = WavOutput::create_intermediate(&staged, 48_000).unwrap();
        out.write(&[0.25, -0.75, 0.5, 0.0]).unwrap();
        let part = out.finish_unrenamed().unwrap();
        assert_eq!(part, dir.path().join("staged.wav.render.part"));
        assert!(!staged.exists());
        let mut reader = FloatReader::open(&part).unwrap();
        assert_eq!(reader.frames(), 2);
        let mut buf = Vec::new();
        reader.seek(1).unwrap();
        assert_eq!(reader.read(&mut buf, 8).unwrap(), 1);
        assert_eq!(buf, vec![0.5, 0.0]);
    }
}
