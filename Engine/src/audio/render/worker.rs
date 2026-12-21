//! The render loop: take over the engine, render the range and its tail block by block, hand the
//! engine back.

use crossbeam::channel::Sender;
use std::fmt;
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use tracing::{info, warn};

use super::post::{self, PartFile};
use super::wav::WavOutput;
use super::{AnalysisTaps, RenderJob, RenderTail};
use crate::audio::analysis::{Analyzer, AnalyzerConfig};
use crate::audio::block_clock::{BlockClock, OFFLINE_BLOCK_TIMEOUT};
use crate::audio::clip::{ClipLoadState, ClipType};
use crate::audio::commands::EngineStatus;
use crate::audio::devices::clap_host::subprocess_adapter::PluginIpcHandle;
use crate::audio::devices::clap_host::SubprocessClapAdapter;
use crate::audio::devices::container;
use crate::audio::mixing::mix_and_output;
use crate::audio::processing::{frames_before_tick, process_audio};
use crate::audio::state::EngineState;
use crate::audio::types::{ChannelId, Tick};

/// Master channel ID.
const MASTER_CHANNEL_ID: ChannelId = 1;

/// How long to wait for plugins, SFZ files and audio clips to finish loading.
const READY_TIMEOUT: Duration = Duration::from_secs(60);

/// How often the readiness wait checks again.
const READY_POLL: Duration = Duration::from_millis(20);

/// How often progress is reported.
const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);

/// An until-silent tail ends after the master has stayed below `SILENCE_LEVEL` this long.
pub const SILENCE_HOLD: Duration = Duration::from_secs(1);

/// Peak level (−90 dBFS) below which the master counts as silent.
const SILENCE_LEVEL: f32 = 3.162e-5;

/// Why a render didn't produce its files.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RenderError {
    Cancelled,
    Failed(String),
}

impl fmt::Display for RenderError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RenderError::Cancelled => f.write_str("cancelled"),
            RenderError::Failed(message) => f.write_str(message),
        }
    }
}

impl From<String> for RenderError {
    fn from(message: String) -> Self {
        RenderError::Failed(message)
    }
}

/// Render `job` on this thread and return the files written (master first, then stems, then
/// pre-device stems).
///
/// The live callback outputs silence from the start until the engine is handed back; the
/// transport is stopped first and its playhead restored afterwards, whether the render
/// succeeded, failed or was cancelled. The caller reports the outcome.
pub fn run_render(
    job: &RenderJob,
    state: &Mutex<EngineState>,
    status_tx: &Sender<EngineStatus>,
) -> Result<Vec<PathBuf>, RenderError> {
    let sample_rate = lock(state).device_sample_rate;
    job.validate(sample_rate.round() as u32)?;

    let started = Instant::now();
    let mut render = Render::begin(job, state, status_tx, sample_rate);
    let result = render.run();
    render.end();
    if let Ok(outputs) = &result {
        let seconds = render.frames_written as f64 / sample_rate as f64;
        let elapsed = started.elapsed().as_secs_f64();
        info!(
            "Render {} done: {:.1} s of audio in {:.1} s ({:.0}x real time), {} file(s)",
            job.job_id,
            seconds,
            elapsed,
            seconds / elapsed.max(1e-6),
            outputs.len()
        );
    }
    result
}

/// Lock the engine state, recovering it if a command panicked while holding it.
fn lock(state: &Mutex<EngineState>) -> MutexGuard<'_, EngineState> {
    state
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Audio of one channel to write, copied out of the state each block.
struct Tap {
    channel_id: ChannelId,
    /// Copy the channel before its devices, fader and pan run (a pre-device stem).
    pre_devices: bool,
    /// Where the finished file goes.
    path: PathBuf,
    output: WavOutput,
    interleaved: Vec<f32>,
    /// The channel's path latency at render start: leading frames that are compensation delay,
    /// not part of the range.
    skip: u64,
    /// Frames rendered so far, counting the skipped ones.
    seen: u64,
    /// Frames written to the file so far.
    written: u64,
    /// Most frames the file may hold, once a fixed-length tail pins the render's length.
    cap: Option<u64>,
}

impl Tap {
    /// Write the block just copied into `interleaved`, minus the frames still inside `skip` and
    /// the ones past `cap`.
    fn write_block(&mut self) -> Result<(), RenderError> {
        let frames = (self.interleaved.len() / 2) as u64;
        let first = self.skip.saturating_sub(self.seen).min(frames);
        let mut last = frames;
        if let Some(cap) = self.cap {
            last = last.min(first + cap.saturating_sub(self.written));
        }
        self.seen += frames;
        if last > first {
            self.output
                .write(&self.interleaved[first as usize * 2..last as usize * 2])?;
            self.written += last - first;
        }
        Ok(())
    }
}

/// An analysis in progress: the analyzer and the channel audio copied out for it each block.
struct AnalysisRun {
    analyzer: Analyzer,
    /// One interleaved buffer per analyzer tap, in the analyzer's order.
    buffers: Vec<(ChannelId, Vec<f32>)>,
    /// Tick of the current block's first frame.
    block_start_tick: f64,
    /// Tick of the render's first frame.
    first_tick: Option<f64>,
    /// Each tap's path latency at render start, in the order of `buffers`.
    skips: Vec<u64>,
    /// Frames rendered so far, counting the skipped ones.
    seen: u64,
    /// Compensated frames each tap holds, waiting for the slowest tap's.
    pending: Vec<Vec<f32>>,
    /// Frames handed to the analyzer so far.
    analyzed: u64,
    /// Frames in the range, once it has been rendered.
    range_frames: Option<u64>,
    /// Set once the whole range has been analyzed; the tail is not.
    done: bool,
}

impl AnalysisRun {
    /// The range has been rendered and is `frames` long. The taps' delayed ends of it may still
    /// come out of the tail.
    fn range_rendered(&mut self, frames: u64) {
        self.range_frames = Some(frames);
        self.done = self.analyzed >= frames;
    }

    /// Line the block in `buffers` up by each tap's latency and analyze the frames every tap
    /// has by now.
    fn analyze_block(&mut self, frames: usize) {
        let lagging = self.skips.iter().any(|&skip| skip > 0);
        for ((_, buffer), (&skip, pending)) in self
            .buffers
            .iter()
            .zip(self.skips.iter().zip(&mut self.pending))
        {
            let first = skip.saturating_sub(self.seen).min(frames as u64) as usize;
            pending.extend_from_slice(&buffer[first * 2..frames * 2]);
        }
        self.seen += frames as u64;
        let ready = self.pending.iter().map(|p| p.len() / 2).min().unwrap_or(0);
        if ready > 0 {
            let slices: Vec<&[f32]> = self.pending.iter().map(|p| &p[..ready * 2]).collect();
            // With latency to line up, the blocks no longer start where the render's do: the
            // first starts at the render's start and the analyzer's own clock carries on.
            let start = match (lagging, self.analyzed) {
                (false, _) => self.block_start_tick,
                (true, 0) => self.first_tick.unwrap_or(self.block_start_tick),
                (true, _) => self.analyzer.next_tick(),
            };
            self.analyzer.process_block(start, ready, &slices);
            for pending in &mut self.pending {
                pending.drain(..ready * 2);
            }
            self.analyzed += ready as u64;
        }
        if self
            .range_frames
            .is_some_and(|range| self.analyzed >= range)
        {
            self.done = true;
        }
    }
}

/// A render in progress. `begin` takes the engine over; `end` must run to hand it back.
struct Render<'a> {
    job: &'a RenderJob,
    state: &'a Mutex<EngineState>,
    status_tx: &'a Sender<EngineStatus>,
    sample_rate: f32,
    /// The engine's plugin clock, in offline mode while blocks render.
    block_clock: Arc<BlockClock>,
    /// Playhead before the render, restored at the end.
    saved_tick: Tick,
    /// Plugins switched to offline mode, switched back at the end.
    plugins: Vec<PluginIpcHandle>,
    frames_written: u64,
    analysis: Option<AnalysisRun>,
    /// Estimated frames in the range plus the longest tail, for progress.
    frames_expected: u64,
    last_progress: Instant,
    /// Tick-crossing scratch for `frames_before_tick`.
    rates: Vec<f64>,
    tick_events: Vec<(Tick, usize)>,
    /// `mix_and_output` writes the hardware buffer here; the render reads channels directly.
    hardware_scratch: Vec<f32>,
    /// Device events (sleep, data streams) during the render go nowhere: devices are kept
    /// awake, and Godot doesn't need spectrum frames at render speed.
    device_events: Sender<EngineStatus>,
    /// Clip instance mute flags saved around a solo block (`job.solo_instance`), in the state's
    /// iteration order.
    saved_mutes: Vec<bool>,
}

impl<'a> Render<'a> {
    /// Take the engine over: silence the live callback and stop the transport.
    fn begin(
        job: &'a RenderJob,
        state: &'a Mutex<EngineState>,
        status_tx: &'a Sender<EngineStatus>,
        sample_rate: f32,
    ) -> Self {
        let render_start = job.render_start_tick();
        let (saved_tick, was_playing, frames_expected, block_clock) = {
            let state = lock(state);
            state.rendering.store(true, Ordering::Release);
            let was_playing = state.get_is_playing();
            state.set_is_playing(false);
            let settings = &state.settings;
            let seconds_at = |tick: Tick| {
                state
                    .tempo_map
                    .seconds_at(tick as f64, settings.tempo as f64, settings.ppq as f64)
            };
            let range_seconds = seconds_at(job.end_tick) - seconds_at(render_start);
            let tail_seconds = job.tail.max_seconds() as f64;
            let expected = ((range_seconds + tail_seconds) * sample_rate as f64).max(1.0);
            (
                state.get_current_tick(),
                was_playing,
                expected as u64,
                state.block_clock.clone(),
            )
        };
        if was_playing {
            let _ = status_tx.send(EngineStatus::PlayingStateChanged(false));
        }
        info!(
            "Render {} started: ticks {}..{}, tail {:?}, {} block",
            job.job_id, job.start_tick, job.end_tick, job.tail, job.block_frames
        );
        let (device_events, _) = crossbeam::channel::bounded(1);
        Self {
            job,
            state,
            status_tx,
            sample_rate,
            block_clock,
            saved_tick,
            plugins: Vec::new(),
            frames_written: 0,
            analysis: None,
            frames_expected,
            last_progress: Instant::now(),
            rates: Vec::with_capacity(job.block_frames),
            tick_events: Vec::with_capacity(job.block_frames + 1),
            hardware_scratch: vec![0.0; job.block_frames * 2],
            device_events,
            saved_mutes: Vec::new(),
        }
    }

    /// Wait for the devices, rewind them, render the range and the tail, and finish the files.
    fn run(&mut self) -> Result<Vec<PathBuf>, RenderError> {
        let mut taps = self.open_outputs()?;
        self.analysis = self.open_analysis()?;
        // Compensation delays every file's start; the render runs that long past the tail to
        // make up for what the files drop.
        let max_skip = taps
            .iter()
            .map(|tap| tap.skip)
            .chain(self.analysis.iter().flat_map(|a| a.skips.iter().copied()))
            .max()
            .unwrap_or(0);
        self.frames_expected += max_skip;
        self.wait_until_ready()?;
        self.prepare_devices()?;
        self.render_range(&mut taps)?;
        if let Some(analysis) = &mut self.analysis {
            analysis.range_rendered(self.frames_written);
        }
        self.render_tail(&mut taps, max_skip)?;

        let mut paths = self.finish_files(taps)?;
        paths.extend(self.finish_analysis()?);
        let _ = self.status_tx.try_send(EngineStatus::RenderProgress {
            job_id: self.job.job_id.clone(),
            fraction: 1.0,
        });
        Ok(paths)
    }

    /// Create the WAV files (as `.part` until they're complete), in `RenderOutputs::paths`
    /// order. With per-file options they are float intermediates for `finish_files`.
    fn open_outputs(&self) -> Result<Vec<Tap>, RenderError> {
        let outputs = &self.job.outputs;
        // (channel, pre-devices, latency skip)
        let channels: Vec<(ChannelId, bool, u64)> = {
            let state = lock(self.state);
            if let Some(&(missing, _)) = outputs
                .stems
                .iter()
                .chain(&outputs.pre_stems)
                .find(|(id, _)| !state.channels.contains_key(id))
            {
                return Err(format!("channel {} doesn't exist", missing).into());
            }
            outputs
                .master
                .iter()
                .map(|_| MASTER_CHANNEL_ID)
                .chain(outputs.stems.iter().map(|&(id, _)| id))
                .map(|id| (id, false, path_latency(&state, id)))
                // Before the devices there is no compensation delay to skip.
                .chain(outputs.pre_stems.iter().map(|&(id, _)| (id, true, 0)))
                .collect()
        };
        let rate = self.sample_rate.round() as u32;
        let staged = !outputs.post.is_noop();
        channels
            .into_iter()
            .zip(outputs.paths())
            .map(|((channel_id, pre_devices, skip), path)| {
                let output = if staged {
                    WavOutput::create_intermediate(&path, rate)?
                } else {
                    WavOutput::create(&path, rate, outputs.format, 2)?
                };
                Ok(Tap {
                    channel_id,
                    pre_devices,
                    path,
                    output,
                    interleaved: Vec::with_capacity(self.job.block_frames * 2),
                    skip,
                    seen: 0,
                    written: 0,
                    cap: None,
                })
            })
            .collect()
    }

    /// Build the analyzer: master first, then the requested channels, each once.
    fn open_analysis(&self) -> Result<Option<AnalysisRun>, RenderError> {
        let Some(spec) = &self.job.analysis else {
            return Ok(None);
        };
        let state = lock(self.state);
        let mut channels = vec![MASTER_CHANNEL_ID];
        match &spec.taps {
            AnalysisTaps::Channels(ids) => {
                for &id in ids {
                    if !state.channels.contains_key(&id) {
                        return Err(format!("channel {} doesn't exist", id).into());
                    }
                    if !channels.contains(&id) {
                        channels.push(id);
                    }
                }
            }
            AnalysisTaps::All => {
                let mut ids: Vec<ChannelId> = state.channels.keys().copied().collect();
                ids.sort_unstable();
                channels.extend(ids.into_iter().filter(|&id| id != MASTER_CHANNEL_ID));
            }
        }
        let analyzer = Analyzer::new(AnalyzerConfig {
            sample_rate: self.sample_rate,
            settings: state.settings.clone(),
            tempo_map: state.tempo_map.clone(),
            time_signatures: state.time_signature_map.clone(),
            resolution: spec.resolution,
            range_start_tick: self.job.start_tick as f64,
            range_end_tick: self.job.end_tick as f64,
            taps: channels.iter().map(|&id| id as u32).collect(),
        });
        let skips = channels
            .iter()
            .map(|&id| path_latency(&state, id))
            .collect();
        let pending = channels.iter().map(|_| Vec::new()).collect();
        let buffers = channels
            .into_iter()
            .map(|id| (id, Vec::with_capacity(self.job.block_frames * 2)))
            .collect();
        Ok(Some(AnalysisRun {
            analyzer,
            buffers,
            block_start_tick: 0.0,
            first_tick: None,
            skips,
            seen: 0,
            pending,
            analyzed: 0,
            range_frames: None,
            done: false,
        }))
    }

    /// Finish every tap's file and move it into place. With per-file options each intermediate
    /// gets its second pass first; the files are renamed only once all of them are written, so a
    /// cancel or failure in the middle leaves none of them behind.
    fn finish_files(&self, taps: Vec<Tap>) -> Result<Vec<PathBuf>, RenderError> {
        let outputs = &self.job.outputs;
        if outputs.post.is_noop() {
            return taps
                .into_iter()
                .map(|tap| tap.output.finish().map_err(RenderError::from))
                .collect();
        }
        let mut staged = Vec::with_capacity(taps.len());
        for tap in taps {
            let part = PartFile::new(tap.output.finish_unrenamed()?);
            staged.push((part, tap.path));
        }
        let rate = self.sample_rate.round() as u32;
        let mut finished = Vec::with_capacity(staged.len());
        for (part, path) in &staged {
            self.check_cancelled()?;
            let file = post::write_final(
                part.path(),
                path,
                outputs.format,
                rate,
                &outputs.post,
                &self.job.cancel,
            )
            .map_err(|e| {
                if self.job.is_cancelled() {
                    RenderError::Cancelled
                } else {
                    RenderError::Failed(e)
                }
            })?;
            finished.push((file, path.clone()));
        }
        drop(staged);
        finished
            .into_iter()
            .map(|(file, path)| file.rename_to(&path).map_err(RenderError::from))
            .collect()
    }

    /// Write the analysis JSON (as `.part` until complete) and return its path.
    fn finish_analysis(&mut self) -> Result<Option<PathBuf>, RenderError> {
        let (Some(run), Some(spec)) = (self.analysis.take(), &self.job.analysis) else {
            return Ok(None);
        };
        let json = run
            .analyzer
            .finish()
            .to_json()
            .map_err(|e| format!("couldn't serialize the analysis: {}", e))?;
        let fail = |e: std::io::Error| format!("couldn't write {}: {}", spec.path.display(), e);
        if let Some(dir) = spec.path.parent().filter(|d| !d.as_os_str().is_empty()) {
            std::fs::create_dir_all(dir).map_err(fail)?;
        }
        let mut part = spec.path.clone().into_os_string();
        part.push(".part");
        let part = PathBuf::from(part);
        std::fs::write(&part, json).map_err(fail)?;
        std::fs::rename(&part, &spec.path).map_err(fail)?;
        Ok(Some(spec.path.clone()))
    }

    fn check_cancelled(&self) -> Result<(), RenderError> {
        if self.job.is_cancelled() {
            Err(RenderError::Cancelled)
        } else {
            Ok(())
        }
    }

    /// Wait until no plugin or SFZ file is still loading and every audio clip in the range is
    /// decoded. Fails when a device failed or crashed, or after `READY_TIMEOUT`.
    fn wait_until_ready(&self) -> Result<(), RenderError> {
        let deadline = Instant::now() + READY_TIMEOUT;
        let mut logged = String::new();
        loop {
            self.check_cancelled()?;
            let Some(pending) = find_unready(&mut lock(self.state), self.job)? else {
                return Ok(());
            };
            if Instant::now() >= deadline {
                return Err(format!("timed out waiting for {} to load", pending).into());
            }
            if pending != logged {
                info!("Render {} waiting for {} to load", self.job.job_id, pending);
                logged = pending;
            }
            std::thread::sleep(READY_POLL);
        }
    }

    /// Reset every device so nothing from live playback leaks in, switch plugins to offline
    /// rendering, and put the playhead at the start of the range, playing.
    fn prepare_devices(&mut self) -> Result<(), RenderError> {
        {
            let mut state = lock(self.state);
            reset_engine_devices(&mut state);
            for channel in state.channels.values_mut() {
                container::visit_devices_mut(&mut channel.devices, &mut |_, device| {
                    if let Some(plugin) =
                        device.as_any_mut().downcast_mut::<SubprocessClapAdapter>()
                    {
                        if plugin.load().is_ready() {
                            self.plugins.push(plugin.ipc_handle());
                        }
                    }
                });
            }
        }

        // Blocking round trips, with the state lock released. The reset reply means the host
        // queued it on its audio thread, which applies it before the first render block.
        for plugin in &self.plugins {
            match plugin.set_render_mode(true) {
                Ok(true) => info!("Plugin {} renders in offline mode", plugin.device_name()),
                Ok(false) => {}
                Err(e) => warn!(
                    "Couldn't switch plugin {} to offline rendering: {}",
                    plugin.device_name(),
                    e
                ),
            }
            plugin
                .reset()
                .map_err(|e| format!("couldn't reset plugin {}: {}", plugin.device_name(), e))?;
        }

        let state = lock(self.state);
        state.set_current_tick(self.job.render_start_tick());
        state.set_fractional_tick_accumulator(0.0);
        state.request_playhead_midi_dispatch();
        state.set_is_playing(true);
        self.block_clock.begin_offline();
        Ok(())
    }

    /// Render from the start tick up to the frame before the end tick's MIDI would play.
    fn render_range(&mut self, taps: &mut [Tap]) -> Result<(), RenderError> {
        // The range can't take longer than its tempo-map length; the slack covers rounding.
        let limit = self.frames_expected + self.sample_rate as u64;
        loop {
            self.check_cancelled()?;
            let rendered = {
                let mut state = lock(self.state);
                self.check_rate(&state)?;
                let frames = frames_before_tick(
                    &state,
                    self.job.end_tick,
                    self.job.block_frames,
                    self.sample_rate,
                    &mut self.rates,
                    &mut self.tick_events,
                );
                if frames > 0 {
                    self.render_block(&mut state, frames, taps);
                }
                frames
            };
            if rendered == 0 {
                break;
            }
            self.after_block(taps, rendered)?;
            if self.frames_written > limit {
                return Err("the playhead didn't reach the end of the range"
                    .to_string()
                    .into());
            }
        }

        // Stop like the transport does: release held clip notes and let devices ring on.
        let mut state = lock(self.state);
        state.set_is_playing(false);
        for channel in state.channels.values_mut() {
            channel.release_clip_notes();
        }
        Ok(())
    }

    /// Render the tail with the transport stopped.
    ///
    /// The files drop their first `skip` frames, so the render runs `max_skip` frames longer than
    /// the tail to keep them the length they'd have without the latency. Until-silent tails
    /// don't look for silence before then: delayed audio is still on its way out of the paths.
    fn render_tail(&mut self, taps: &mut [Tap], max_skip: u64) -> Result<(), RenderError> {
        let tail_frames =
            (self.job.tail.max_seconds() as f64 * self.sample_rate as f64).round() as u64;
        let max_frames = tail_frames + max_skip;
        let hold_frames = (SILENCE_HOLD.as_secs_f64() * self.sample_rate as f64) as u64;
        let until_silent = matches!(self.job.tail, RenderTail::UntilSilent { .. });
        if !until_silent {
            // A tap with less latency than the longest would run longer than the range and tail.
            for tap in taps.iter_mut() {
                tap.cap = Some(self.frames_written + tail_frames);
            }
        }
        let mut rendered = 0;
        let mut silent_frames = 0;
        while rendered < max_frames {
            self.check_cancelled()?;
            let frames = (max_frames - rendered).min(self.job.block_frames as u64) as usize;
            let peak = {
                let mut state = lock(self.state);
                self.check_rate(&state)?;
                self.render_block(&mut state, frames, taps);
                master_peak(&state, frames)
            };
            self.after_block(taps, frames)?;
            rendered += frames as u64;
            if until_silent && rendered >= max_skip {
                silent_frames = if peak < SILENCE_LEVEL {
                    silent_frames + frames as u64
                } else {
                    0
                };
                if silent_frames >= hold_frames {
                    break;
                }
            }
        }
        Ok(())
    }

    /// A device-rate change would leave devices prepared for another rate than the file's.
    fn check_rate(&self, state: &EngineState) -> Result<(), RenderError> {
        if state.device_sample_rate != self.sample_rate {
            return Err(format!(
                "the engine's sample rate changed to {} Hz during the render",
                state.device_sample_rate
            )
            .into());
        }
        Ok(())
    }

    /// Render one block under the lock and copy the tapped channels out.
    fn render_block(&mut self, state: &mut EngineState, frames: usize, taps: &mut [Tap]) {
        // Live MIDI played during a render must not end up in it.
        for channel in state.channels.values_mut() {
            while channel.midi_queue.pop().is_some() {}
            // Devices that sleep on wall-clock time would sleep at different points in two
            // renders of the same range; keeping them awake makes renders repeatable and
            // keeps quiet tails in.
            container::visit_devices_mut(&mut channel.devices, &mut |_, device| {
                device.mark_activity()
            });
            channel.clear_buffers();
        }

        if let Some(run) = &mut self.analysis {
            run.block_start_tick =
                state.get_current_tick() as f64 + state.get_fractional_tick_accumulator();
            run.first_tick.get_or_insert(run.block_start_tick);
        }

        // A render plays its range straight through: the live loop region would wrap the
        // playhead back before the end tick. Suspended per block, so a loop change sent during
        // the render still lands in the live state.
        let live_loop = state.loop_region.take();
        // Clip export: only the target instance plays. The flags are swapped and restored within
        // this lock hold, so the live state never sees them and a mute sent meanwhile lands.
        let job = self.job;
        let solo = job.solo_instance.as_ref();
        if let Some((track_id, instance_id)) = solo {
            self.saved_mutes.clear();
            for (&id, track) in state.tracks.iter_mut() {
                for instance in &mut track.clip_instances {
                    self.saved_mutes.push(instance.muted);
                    instance.muted = !(id == *track_id && instance.id == *instance_id);
                }
            }
        }
        self.block_clock.publish_offline_block();
        process_audio(state, frames, self.sample_rate, Instant::now());
        if solo.is_some() {
            let mut saved = self.saved_mutes.iter();
            for track in state.tracks.values_mut() {
                for instance in &mut track.clip_instances {
                    if let Some(&muted) = saved.next() {
                        instance.muted = muted;
                    }
                }
            }
        }
        state.loop_region = live_loop;

        // Before mixing, a channel buffer holds only what its clips put there: the clip audio
        // as placed, before devices, fader and pan.
        for tap in taps.iter_mut().filter(|tap| tap.pre_devices) {
            copy_channel(state, tap.channel_id, frames, &mut tap.interleaved);
        }
        mix_and_output(
            state,
            &mut self.hardware_scratch[..frames * 2],
            2,
            frames,
            &self.device_events,
        );

        // After mixing, every channel buffer holds that channel's post-fader, post-pan output.
        for tap in taps.iter_mut().filter(|tap| !tap.pre_devices) {
            copy_channel(state, tap.channel_id, frames, &mut tap.interleaved);
        }
        if let Some(run) = self.analysis.as_mut().filter(|run| !run.done) {
            for (channel_id, buffer) in &mut run.buffers {
                buffer.clear();
                match state.channels.get(channel_id) {
                    Some(channel) => buffer.extend(
                        channel.buffer_left[..frames]
                            .iter()
                            .zip(&channel.buffer_right[..frames])
                            .flat_map(|(&l, &r)| [l, r]),
                    ),
                    None => buffer.resize(frames * 2, 0.0),
                }
            }
        }
    }

    /// With the lock released: fail on a plugin that missed its block, write the block, report
    /// progress.
    fn after_block(&mut self, taps: &mut [Tap], frames: usize) -> Result<(), RenderError> {
        if self.block_clock.take_offline_misses() > 0 {
            return Err(format!(
                "a plugin didn't finish a block within {} s (or its host crashed); the render would have a gap",
                OFFLINE_BLOCK_TIMEOUT.as_secs()
            )
            .into());
        }
        for tap in taps.iter_mut() {
            tap.write_block()?;
        }
        if let Some(run) = self.analysis.as_mut().filter(|run| !run.done) {
            run.analyze_block(frames);
        }
        self.frames_written += frames as u64;
        if self.last_progress.elapsed() >= PROGRESS_INTERVAL {
            self.last_progress = Instant::now();
            let fraction = (self.frames_written as f64 / self.frames_expected as f64).min(0.99);
            let _ = self.status_tx.try_send(EngineStatus::RenderProgress {
                job_id: self.job.job_id.clone(),
                fraction: fraction as f32,
            });
        }
        Ok(())
    }

    /// Hand the engine back: silence and reset the devices, return plugins to realtime, restore
    /// the playhead, then let the live callback run again.
    fn end(&mut self) {
        {
            let mut state = lock(self.state);
            self.block_clock.end_offline();
            state.set_is_playing(false);
            reset_engine_devices(&mut state);
            state.set_current_tick(self.saved_tick);
            state.set_fractional_tick_accumulator(0.0);
            state.dispatch_playhead_tick.store(false, Ordering::Release);
        }
        for plugin in &self.plugins {
            if let Err(e) = plugin.set_render_mode(false) {
                warn!(
                    "Couldn't switch plugin {} back to realtime rendering: {}",
                    plugin.device_name(),
                    e
                );
            }
            if let Err(e) = plugin.reset() {
                warn!(
                    "Couldn't reset plugin {} after rendering: {}",
                    plugin.device_name(),
                    e
                );
            }
        }
        lock(self.state).rendering.store(false, Ordering::Release);
        let _ = self
            .status_tx
            .send(EngineStatus::PlayheadUpdate(self.saved_tick));
    }
}

/// Copy a channel's first `frames` frames into `interleaved`; silence once the channel is gone
/// (removed during the render).
fn copy_channel(
    state: &EngineState,
    channel_id: ChannelId,
    frames: usize,
    interleaved: &mut Vec<f32>,
) {
    interleaved.clear();
    match state.channels.get(&channel_id) {
        Some(channel) => interleaved.extend(
            channel.buffer_left[..frames]
                .iter()
                .zip(&channel.buffer_right[..frames])
                .flat_map(|(&l, &r)| [l, r]),
        ),
        None => interleaved.resize(frames * 2, 0.0),
    }
}

/// Frames the channel's audio trails the project timeline by: its path latency in the
/// installed compensation plan.
fn path_latency(state: &EngineState, channel_id: ChannelId) -> u64 {
    state
        .channels
        .get(&channel_id)
        .map_or(0, |channel| channel.latency.out_frames as u64)
}

/// Release held clip notes, reset every device (nested ones included), and forget clip playback
/// positions and scheduled MIDI. Plugins get a fire-and-forget reset here; the render also waits
/// for one.
fn reset_engine_devices(state: &mut EngineState) {
    for channel in state.channels.values_mut() {
        channel.release_clip_notes();
        while channel.midi_queue.pop().is_some() {}
        channel.scheduled_midi_events.clear();
        container::visit_devices_mut(&mut channel.devices, &mut |_, device| device.reset());
        // Stage delay lines and the room tail carry history like a device does (spec 051).
        if let Some(stage) = channel.stage.as_mut() {
            stage.reset();
        }
        if let Some(tail) = channel.stage_tail.as_mut() {
            tail.reset();
        }
    }
    for track in state.tracks.values_mut() {
        for instance in &mut track.clip_instances {
            instance.playback_position = None;
        }
    }
}

/// Peak of the master over the block's first `frames` frames.
fn master_peak(state: &EngineState, frames: usize) -> f32 {
    state
        .channels
        .get(&MASTER_CHANNEL_ID)
        .map_or(0.0, |master| {
            master.buffer_left[..frames]
                .iter()
                .chain(&master.buffer_right[..frames])
                .fold(0.0f32, |peak, &s| peak.max(s.abs()))
        })
}

/// The first thing still loading, or None when the job can start. A device that failed to load
/// or crashed fails the job; bypassed and deactivated devices are ignored.
fn find_unready(state: &mut EngineState, job: &RenderJob) -> Result<Option<String>, String> {
    let mut pending = None;
    let mut failure = None;
    for channel in state.channels.values_mut() {
        let channel_name = &channel.name;
        container::visit_devices_mut(&mut channel.devices, &mut |_, device| {
            if failure.is_some() || !device.is_enabled() || !device.is_active() {
                return;
            }
            let Some(label) = device.loading_state() else {
                return;
            };
            let what = format!("{} on channel '{}'", device.device_name(), channel_name);
            if label == "loading" {
                pending.get_or_insert(what);
            } else if let Some(reason) = label.strip_prefix("failed:") {
                failure = Some(format!("{} failed to load: {}", what, reason));
            } else if let Some(reason) = label.strip_prefix("crashed:") {
                failure = Some(format!("{} crashed: {}", what, reason));
            }
        });
    }
    if let Some(failure) = failure {
        return Err(failure);
    }

    if let Some((track_id, instance_id)) = &job.solo_instance {
        let exists = state
            .tracks
            .get(track_id)
            .is_some_and(|track| track.clip_instances.iter().any(|i| &i.id == instance_id));
        if !exists {
            return Err(format!(
                "clip instance {} on track {} doesn't exist",
                instance_id, track_id
            ));
        }
    }

    for (&track_id, track) in &state.tracks {
        for instance in &track.clip_instances {
            let in_range =
                instance.start_tick < job.end_tick && instance.end_tick() > job.render_start_tick();
            // With a solo instance only its clip plays (muted or not), so only it must load.
            let plays = match &job.solo_instance {
                Some((solo_track, solo_id)) => track_id == *solo_track && instance.id == *solo_id,
                None => !instance.muted,
            };
            if !plays || !in_range {
                continue;
            }
            let Some(clip) = state.clips.get(&instance.clip_id) else {
                continue;
            };
            if clip.clip_type != ClipType::Audio {
                continue;
            }
            match &clip.load_state {
                ClipLoadState::Loading { .. } => {
                    pending.get_or_insert_with(|| format!("audio clip '{}'", clip.name));
                }
                ClipLoadState::Failed { message, .. } => {
                    return Err(format!(
                        "audio clip '{}' failed to load: {}",
                        clip.name, message
                    ));
                }
                ClipLoadState::Unloaded | ClipLoadState::Ready { .. } => {}
            }
        }
    }
    Ok(pending)
}

#[cfg(test)]
mod tests {
    use super::super::{AnalysisSpec, PreRoll, RenderJob, DEFAULT_BLOCK_FRAMES};
    use super::*;
    use crate::audio::analysis::{AnalysisResult, Resolution};
    use crate::audio::channel::Channel;
    use crate::audio::clip::{Clip, ClipInstance, ClipNote};
    use crate::audio::devices::{
        AudioDevice, DeviceCategory, DeviceVariant, ParamId, ParamInfo, ParamValue, PolySynthDevice,
    };
    use crate::audio::stream::MAX_BLOCK_FRAMES;
    use crate::audio::track::Track;
    use std::path::Path;
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;

    const SR: f32 = 48_000.0;
    /// One bar of 4/4 at 960 PPQ; two seconds (96 000 frames) at the default 120 BPM.
    const BAR: Tick = 3840;

    /// A project with a polysynth on channel 2 playing `notes` as (start tick, length, pitch)
    /// from a clip placed at tick 0 and lasting `length` ticks.
    fn project(notes: &[(Tick, Tick, u8)], length: Tick) -> Mutex<EngineState> {
        let mut state = EngineState::default();
        state.device_sample_rate = SR;
        state.ensure_master_channel(MAX_BLOCK_FRAMES);

        let mut channel = Channel::new(2, "Synth".to_string(), MAX_BLOCK_FRAMES, SR);
        let mut synth = PolySynthDevice::new(SR);
        synth.prepare(SR, MAX_BLOCK_FRAMES);
        channel.devices.push(Box::new(synth));
        state.channels.insert(2, channel);

        let mut clip = Clip::new("c".to_string(), "Clip".to_string(), ClipType::Midi);
        for (i, &(start_tick, duration_ticks, note)) in notes.iter().enumerate() {
            clip.midi_notes.push(ClipNote {
                id: i as _,
                note,
                velocity: 100.0 / 127.0,
                release: crate::audio::DEFAULT_RELEASE,
                start_tick,
                duration_ticks,
            });
        }
        clip.content_length_ticks = length;
        state.clips.insert("c".to_string(), clip);
        let mut track = Track::new(1, 2);
        track.clip_instances.push(ClipInstance::new(
            "i".to_string(),
            "c".to_string(),
            0,
            length,
        ));
        state.tracks.insert(1, track);
        Mutex::new(state)
    }

    fn master_job(dir: &Path, name: &str, start: Tick, end: Tick, tail: RenderTail) -> RenderJob {
        let mut job = RenderJob::new(name, start, end);
        job.tail = tail;
        job.outputs.master = Some(dir.join(format!("{}.wav", name)));
        job
    }

    fn read_wav(path: &Path) -> Vec<f32> {
        hound::WavReader::open(path)
            .unwrap()
            .samples::<f32>()
            .map(Result::unwrap)
            .collect()
    }

    fn render(state: &Mutex<EngineState>, job: &RenderJob) -> Result<Vec<PathBuf>, RenderError> {
        let (status_tx, _status_rx) = crossbeam::channel::unbounded();
        run_render(job, state, &status_tx)
    }

    #[test]
    fn render_covers_the_range_plus_the_tail() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60), (1920, 960, 64)], BAR);
        let job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(0.5));

        let outputs = render(&state, &job).unwrap();
        assert_eq!(outputs, vec![dir.path().join("mix.wav")]);
        let samples = read_wav(&outputs[0]);
        let frames = samples.len() as i64 / 2;
        // Two seconds of range plus half a second of tail; the range stops on the frame
        // before the end tick would fire, which can be one short of the exact length.
        assert!((frames - 120_000).abs() <= 1, "{frames} frames");
        assert!(
            samples.iter().any(|s| s.abs() > 0.01),
            "the synth is audible"
        );
        assert!(!dir.path().join("mix.wav.part").exists());
    }

    #[test]
    fn two_renders_of_a_range_are_identical() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 1440, 48), (960, 1920, 55), (2880, 960, 67)], BAR);
        let first = master_job(dir.path(), "a", 960, BAR, RenderTail::Seconds(1.0));
        let second = master_job(dir.path(), "b", 960, BAR, RenderTail::Seconds(1.0));

        let a = read_wav(&render(&state, &first).unwrap()[0]);
        // Live playback between the renders, still sounding when the second one starts, must
        // not change it.
        {
            let (status_tx, _status_rx) = crossbeam::channel::unbounded();
            let mut state = state.lock().unwrap();
            state.set_current_tick(480);
            state.set_is_playing(true);
            state.request_playhead_midi_dispatch();
            let mut out = vec![0.0; 1024];
            for _ in 0..40 {
                for channel in state.channels.values_mut() {
                    channel.clear_buffers();
                }
                process_audio(&mut state, 512, SR, Instant::now());
                mix_and_output(&mut state, &mut out, 2, 512, &status_tx);
            }
            assert!(
                out.iter().any(|s| s.abs() > 0.01),
                "live playback is sounding"
            );
        }
        let b = read_wav(&render(&state, &second).unwrap()[0]);
        assert_eq!(a.len(), b.len());
        assert!(a == b, "renders differ");
    }

    #[test]
    fn render_ignores_the_loop_region() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60), (BAR + 960, 960, 64)], 2 * BAR);
        // Looping the first bar while exporting two used to wrap the playhead forever.
        state.lock().unwrap().loop_region = Some((0, BAR));
        let job = master_job(dir.path(), "mix", 0, 2 * BAR, RenderTail::Seconds(0.5));

        let samples = read_wav(&render(&state, &job).unwrap()[0]);
        let frames = samples.len() as i64 / 2;
        assert!((frames - 216_000).abs() <= 1, "{frames} frames");
        assert_eq!(state.lock().unwrap().loop_region, Some((0, BAR)));
    }

    #[test]
    fn render_excludes_metronome() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 1440, 48), (960, 1920, 55), (2880, 960, 67)], BAR);
        let off = master_job(dir.path(), "off", 0, BAR, RenderTail::Seconds(0.5));
        let on = master_job(dir.path(), "on", 0, BAR, RenderTail::Seconds(0.5));

        let without = read_wav(&render(&state, &off).unwrap()[0]);
        {
            // Enabled, with an audition waiting and a downbeat click due at tick 0.
            let mut state = state.lock().unwrap();
            state.metronome.set_enabled(true);
            state.metronome.audition(4);
        }
        let with = read_wav(&render(&state, &on).unwrap()[0]);
        assert!(
            without.iter().any(|s| s.abs() > 0.01),
            "the synth is audible"
        );
        assert_eq!(without.len(), with.len());
        assert!(without == with, "the click is in the render");
    }

    /// The polysynth project with channel 2 as a stage source (off center, size 3 m, with a
    /// wide room) feeding a Stage return, channel 3, that routes to master.
    fn stage_project(length: Tick) -> Mutex<EngineState> {
        use crate::audio::channel::PanMode;
        use crate::audio::stage::source::StageSource;
        use crate::audio::stage::tail::StageTail;
        use crate::audio::stage::RoomModel;

        let state = project(&[(0, 960, 60), (960, 960, 67), (2880, 480, 72)], length);
        {
            let mut guard = state.lock().unwrap();
            let room = RoomModel::default();
            guard.stage.room = room;
            guard.stage.return_channel_id = Some(3);
            let mut stage_return = Channel::new(3, "Stage".to_string(), MAX_BLOCK_FRAMES, SR);
            stage_return.output_channel_id = Some(1);
            let mut tail = StageTail::new(SR, MAX_BLOCK_FRAMES);
            tail.configure(&room);
            stage_return.stage_tail = Some(Box::new(tail));
            guard.channels.insert(3, stage_return);

            let source = guard.channels.get_mut(&2).unwrap();
            source.output_channel_id = Some(1);
            source.pan_mode = PanMode::Stage;
            let mut stage = StageSource::new(SR, MAX_BLOCK_FRAMES);
            stage.set_room(room);
            source.stage = Some(Box::new(stage));
            source.stage_feed = Some(3);
            source.stage_params.x = 4.0;
            source.stage_params.y = 8.0;
            source.stage_params.size = 3.0;
        }
        state
    }

    /// REQ-029: the stage renders the same offline as through the real-time block loop, with
    /// stale stage history from earlier playback reset first.
    #[test]
    fn stage_offline_matches_realtime() {
        const BLOCK: usize = 512;
        let dir = tempfile::tempdir().unwrap();

        // The real-time path: the callback's sequence of calls, one block at a time.
        let live = stage_project(BAR);
        let mut expected = Vec::new();
        {
            let (status_tx, _status_rx) = crossbeam::channel::unbounded();
            let mut state = live.lock().unwrap();
            state.set_current_tick(0);
            state.set_is_playing(true);
            state.request_playhead_midi_dispatch();
            let mut out = vec![0.0f32; BLOCK * 2];
            for _ in 0..120 {
                for channel in state.channels.values_mut() {
                    channel.clear_buffers();
                    container::visit_devices_mut(&mut channel.devices, &mut |_, device| {
                        device.mark_activity()
                    });
                }
                process_audio(&mut state, BLOCK, SR, Instant::now());
                mix_and_output(&mut state, &mut out, 2, BLOCK, &status_tx);
                expected.extend_from_slice(&out);
            }
        }
        assert!(
            expected.iter().any(|s| s.abs() > 0.01),
            "the stage project is audible"
        );

        // The offline path, on a project that already played (so the stage has history).
        let offline = stage_project(BAR);
        {
            let (status_tx, _status_rx) = crossbeam::channel::unbounded();
            let mut state = offline.lock().unwrap();
            state.set_current_tick(0);
            state.set_is_playing(true);
            state.request_playhead_midi_dispatch();
            let mut out = vec![0.0f32; BLOCK * 2];
            for _ in 0..20 {
                for channel in state.channels.values_mut() {
                    channel.clear_buffers();
                }
                process_audio(&mut state, BLOCK, SR, Instant::now());
                mix_and_output(&mut state, &mut out, 2, BLOCK, &status_tx);
            }
            state.set_is_playing(false);
        }
        let mut job = master_job(dir.path(), "stage", 0, BAR, RenderTail::Seconds(0.0));
        job.block_frames = BLOCK;
        let rendered = read_wav(&render(&offline, &job).unwrap()[0]);

        let len = expected.len().min(rendered.len());
        assert!(len >= 60 * BLOCK * 2, "compared {len} samples");
        let first_difference = expected[..len]
            .iter()
            .zip(&rendered[..len])
            .position(|(a, b)| a.to_bits() != b.to_bits());
        assert_eq!(first_difference, None, "offline and real-time differ");
    }

    #[test]
    fn a_note_on_the_end_tick_is_not_rendered() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(BAR, 960, 60)], 2 * BAR);
        let job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(0.5));

        let samples = read_wav(&render(&state, &job).unwrap()[0]);
        assert!(
            samples.iter().all(|&s| s == 0.0),
            "the next bar's note leaked in"
        );
    }

    #[test]
    fn until_silent_tail_stops_after_the_release() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let job = master_job(
            dir.path(),
            "mix",
            0,
            BAR,
            RenderTail::UntilSilent { max_seconds: 20.0 },
        );

        let frames = read_wav(&render(&state, &job).unwrap()[0]).len() / 2;
        let hold = (SILENCE_HOLD.as_secs_f32() * SR) as usize;
        assert!(frames >= 96_000 + hold - 1, "{frames} frames");
        assert!(
            frames < 96_000 + 10 * SR as usize,
            "{frames} frames: never went silent"
        );
    }

    #[test]
    fn stems_have_the_same_length_as_the_master() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let mut job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(0.25));
        job.outputs.stems.push((2, dir.path().join("synth.wav")));

        let outputs = render(&state, &job).unwrap();
        assert_eq!(outputs.len(), 2);
        let master = read_wav(&outputs[0]);
        let stem = read_wav(&outputs[1]);
        assert_eq!(master.len(), stem.len());
        assert!(stem.iter().any(|s| s.abs() > 0.01));

        job.outputs.stems[0].0 = 42;
        let error = render(&state, &job).unwrap_err();
        assert_eq!(
            error,
            RenderError::Failed("channel 42 doesn't exist".into())
        );
    }

    /// Channel 2 plays a low note and channel 3 a very high one, one clip each, bars 1-4.
    fn bass_and_hat_project() -> Mutex<EngineState> {
        let state = project(&[(0, 4 * BAR, 36)], 4 * BAR);
        {
            let mut state = state.lock().unwrap();
            let mut channel = Channel::new(3, "Hat".to_string(), MAX_BLOCK_FRAMES, SR);
            let mut synth = PolySynthDevice::new(SR);
            synth.prepare(SR, MAX_BLOCK_FRAMES);
            channel.devices.push(Box::new(synth));
            state.channels.insert(3, channel);

            let mut clip = Clip::new("h".to_string(), "Hat".to_string(), ClipType::Midi);
            clip.midi_notes.push(ClipNote {
                id: 0,
                note: 108,
                velocity: 100.0 / 127.0,
                release: crate::audio::DEFAULT_RELEASE,
                start_tick: 0,
                duration_ticks: 4 * BAR,
            });
            clip.content_length_ticks = 4 * BAR;
            state.clips.insert("h".to_string(), clip);
            let mut track = Track::new(2, 3);
            track.clip_instances.push(ClipInstance::new(
                "hi".to_string(),
                "h".to_string(),
                0,
                4 * BAR,
            ));
            state.tracks.insert(2, track);
        }
        state
    }

    fn analysis_job(dir: &Path, start: Tick, end: Tick, taps: AnalysisTaps) -> RenderJob {
        let mut job = RenderJob::new("an", start, end);
        job.analysis = Some(AnalysisSpec {
            taps,
            resolution: Resolution::Bar,
            pre_roll: PreRoll::FromStart,
            path: dir.join("sub").join("an.json"),
        });
        job
    }

    #[test]
    fn analysis_job_reports_each_channels_bands() {
        let dir = tempfile::tempdir().unwrap();
        let state = bass_and_hat_project();
        let job = analysis_job(dir.path(), BAR, 3 * BAR, AnalysisTaps::All);

        let outputs = render(&state, &job).unwrap();
        let path = dir.path().join("sub").join("an.json");
        assert_eq!(outputs, vec![path.clone()], "an analysis job writes no WAV");
        assert!(!path.with_extension("json.part").exists());

        let result: AnalysisResult =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(result.header.taps, vec![1, 2, 3]);
        // Bars 2 and 3 only: the pre-roll and everything after the range are absent.
        let bars: Vec<u32> = result.bars.iter().map(|b| b.bar).collect();
        assert_eq!(bars, vec![2, 3]);
        for bar in &result.bars {
            assert!(bar.frames.abs_diff(96_000) <= 1, "{} frames", bar.frames);
            let metrics = |tap: u32| bar.taps.iter().find(|t| t.tap == tap).unwrap();
            let loudest = |tap: u32| {
                let bands = metrics(tap).bands_db;
                (0..bands.len())
                    .max_by(|&a, &b| bands[a].total_cmp(&bands[b]))
                    .unwrap()
            };
            // sub = 0, bass = 1, himid = 4, air = 5
            assert!(loudest(2) <= 1, "bass channel peaks in {}", loudest(2));
            assert!(loudest(3) >= 4, "hat channel peaks in {}", loudest(3));
            let (bass, hat) = (metrics(2), metrics(3));
            assert!(bass.bands_db[1] > bass.bands_db[5] + 10.0);
            assert!(hat.bands_db[4].max(hat.bands_db[5]) > hat.bands_db[1] + 10.0);
            assert!(metrics(1).lufs > -60.0, "the master has both");
        }
    }

    #[test]
    fn analysis_pre_roll_warms_the_range_start() {
        let dir = tempfile::tempdir().unwrap();
        let state = bass_and_hat_project();
        let channels = AnalysisTaps::Channels(vec![2]);
        let read = |job: RenderJob| -> AnalysisResult {
            render(&state, &job).unwrap();
            let path = job.analysis.unwrap().path;
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
        };

        // The note starts at tick 0. Rendering from the start plays it into bar 3; a one-bar
        // pre-roll begins after the note-on, so nothing sounds.
        let from_start = read(analysis_job(dir.path(), 2 * BAR, 3 * BAR, channels.clone()));
        assert_eq!(from_start.bars.len(), 1);
        assert_eq!(from_start.bars[0].bar, 3);
        assert!(from_start.bars[0].taps[1].lufs > -60.0);

        let mut short = analysis_job(dir.path(), 2 * BAR, 3 * BAR, channels);
        short.analysis.as_mut().unwrap().pre_roll = PreRoll::Ticks(BAR);
        assert_eq!(short.render_start_tick(), BAR);
        let short = read(short);
        assert_eq!(short.bars.len(), 1);
        assert!(short.bars[0].taps[1].lufs < -100.0);
    }

    /// Plan latency compensation for the state and install it, as the command thread does.
    fn install_latency(state: &Mutex<EngineState>) {
        use crate::audio::mixing::latency::{plan, LatencySignature};
        let mut state = state.lock().unwrap();
        let signature = LatencySignature::build(&state.channels);
        let plan = plan(&signature, SR as u32);
        for (sig, channel_plan) in signature.channels.iter().zip(&plan.channels) {
            if let Some(channel) = state.channels.get_mut(&sig.id) {
                channel.latency = channel_plan.to_latency(sig, MAX_BLOCK_FRAMES);
            }
        }
    }

    /// The `project` with a latency device after the synth on channel 2.
    fn delayed_project(
        notes: &[(Tick, Tick, u8)],
        length: Tick,
        delay: usize,
    ) -> Mutex<EngineState> {
        use crate::audio::mixing::test_support::LatencyDevice;
        let state = project(notes, length);
        state
            .lock()
            .unwrap()
            .channels
            .get_mut(&2)
            .unwrap()
            .devices
            .push(Box::new(LatencyDevice::new(delay, 1.0)));
        install_latency(&state);
        state
    }

    fn first_audible(samples: &[f32]) -> usize {
        samples.iter().position(|s| s.abs() > 1e-4).unwrap() / 2
    }

    #[test]
    fn render_trims_latency() {
        let dir = tempfile::tempdir().unwrap();
        let notes = [(0, 960, 60), (1920, 960, 64)];
        let job = |name: &str, tail: RenderTail| {
            let mut job = master_job(dir.path(), name, 0, BAR, tail);
            job.outputs
                .stems
                .push((2, dir.path().join(format!("{name}_stem.wav"))));
            job
        };

        for tail in [
            RenderTail::Seconds(0.5),
            RenderTail::UntilSilent { max_seconds: 5.0 },
        ] {
            let plain = project(&notes, BAR);
            let plain_files = render(&plain, &job("plain", tail)).unwrap();
            let delayed = delayed_project(&notes, BAR, 512);
            assert_eq!(
                delayed.lock().unwrap().channels[&1].latency.out_frames,
                512,
                "the plan reached the master"
            );
            let delayed_files = render(&delayed, &job("delayed", tail)).unwrap();

            for (plain, delayed) in plain_files.iter().zip(&delayed_files) {
                let (plain, delayed) = (read_wav(plain), read_wav(delayed));
                let (a, b) = (first_audible(&plain), first_audible(&delayed));
                assert!(a.abs_diff(b) <= 1, "onset {b} vs {a} without the device");
                // An until-silent tail ends on a block boundary, so the delayed render can
                // end up to a block away from the plain one.
                let slack = match tail {
                    RenderTail::Seconds(_) => 2,
                    _ => 4 * DEFAULT_BLOCK_FRAMES,
                };
                assert!(
                    delayed.len().abs_diff(plain.len()) <= slack,
                    "{} vs {} samples",
                    delayed.len(),
                    plain.len()
                );
                // The range's end made it out of the delay: same audio, not shifted.
                let mid = plain.len() / 2;
                assert!(
                    (plain[mid..mid + 2000].iter().zip(&delayed[mid..mid + 2000]))
                        .all(|(p, d)| (p - d).abs() < 1e-4),
                    "the file follows the timeline"
                );
            }
        }
    }

    #[test]
    fn analysis_ignores_latency() {
        let dir = tempfile::tempdir().unwrap();
        let read = |state: &Mutex<EngineState>| -> AnalysisResult {
            let job = analysis_job(dir.path(), 0, BAR, AnalysisTaps::Channels(vec![2]));
            render(state, &job).unwrap();
            let path = job.analysis.unwrap().path;
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
        };
        let plain = read(&project(&[(0, BAR, 60)], BAR));
        let delayed = read(&delayed_project(&[(0, BAR, 60)], BAR, 512));
        assert_eq!(plain.bars.len(), delayed.bars.len());
        for (p, d) in plain.bars[0].taps.iter().zip(&delayed.bars[0].taps) {
            assert!((p.lufs - d.lufs).abs() < 0.1, "{} vs {}", p.lufs, d.lufs);
        }
    }

    #[test]
    fn analysis_of_a_missing_channel_fails() {
        let dir = tempfile::tempdir().unwrap();
        let state = bass_and_hat_project();
        let job = analysis_job(dir.path(), 0, BAR, AnalysisTaps::Channels(vec![42]));
        assert_eq!(
            render(&state, &job),
            Err(RenderError::Failed("channel 42 doesn't exist".into()))
        );
        assert!(!state.lock().unwrap().is_rendering());
    }

    /// Effect that requests cancellation of the job after it has processed `after` blocks.
    struct Canceller {
        cancel: Arc<AtomicBool>,
        blocks: usize,
        after: usize,
    }

    impl AudioDevice for Canceller {
        fn process_block(&mut self, inputs: &[f32], outputs: &mut [f32], sample_count: usize) {
            outputs[..sample_count * 2].copy_from_slice(&inputs[..sample_count * 2]);
            self.blocks += 1;
            if self.blocks == self.after {
                self.cancel.store(true, Ordering::Release);
            }
        }
        fn set_parameter(&mut self, _: ParamId, _: ParamValue) {}
        fn get_parameter(&self, _: ParamId) -> Option<ParamValue> {
            None
        }
        fn device_id(&self) -> &str {
            "test.canceller"
        }
        fn device_name(&self) -> &str {
            "Canceller"
        }
        fn device_category(&self) -> DeviceCategory {
            DeviceCategory::Effect
        }
        fn device_variant(&self) -> DeviceVariant {
            DeviceVariant::BuiltIn
        }
        fn parameters(&self) -> Vec<ParamInfo> {
            Vec::new()
        }
        fn reset(&mut self) {}
        fn as_any_mut(&mut self) -> &mut dyn std::any::Any {
            self
        }
    }

    #[test]
    fn cancelling_stops_and_hands_the_engine_back() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(1.0));
        {
            let mut state = state.lock().unwrap();
            state.set_current_tick(1234);
            state.set_is_playing(true);
            state
                .channels
                .get_mut(&2)
                .unwrap()
                .devices
                .push(Box::new(Canceller {
                    cancel: Arc::clone(&job.cancel),
                    blocks: 0,
                    after: 3,
                }));
        }

        assert_eq!(render(&state, &job), Err(RenderError::Cancelled));
        let state = state.lock().unwrap();
        assert_eq!(state.get_current_tick(), 1234, "playhead restored");
        assert!(!state.get_is_playing(), "the transport stays stopped");
        assert!(!state.is_rendering());
        assert!(!state.block_clock.is_offline());
        assert!(!dir.path().join("mix.wav").exists());
        assert!(!dir.path().join("mix.wav.part").exists());
    }

    /// Instrument stuck in a load state.
    struct Loading {
        label: &'static str,
        enabled: bool,
    }

    impl AudioDevice for Loading {
        fn process_block(&mut self, _: &[f32], _: &mut [f32], _: usize) {}
        fn set_parameter(&mut self, _: ParamId, _: ParamValue) {}
        fn get_parameter(&self, _: ParamId) -> Option<ParamValue> {
            None
        }
        fn device_id(&self) -> &str {
            "test.loading"
        }
        fn device_name(&self) -> &str {
            "Sampler"
        }
        fn device_category(&self) -> DeviceCategory {
            DeviceCategory::Instrument
        }
        fn device_variant(&self) -> DeviceVariant {
            DeviceVariant::BuiltIn
        }
        fn parameters(&self) -> Vec<ParamInfo> {
            Vec::new()
        }
        fn loading_state(&self) -> Option<String> {
            Some(self.label.to_string())
        }
        fn is_enabled(&self) -> bool {
            self.enabled
        }
        fn set_enabled(&mut self, enabled: bool) {
            self.enabled = enabled;
        }
        fn reset(&mut self) {}
        fn as_any_mut(&mut self) -> &mut dyn std::any::Any {
            self
        }
    }

    #[test]
    fn a_failed_device_fails_the_render() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let mut channel = Channel::new(3, "Keys".to_string(), MAX_BLOCK_FRAMES, SR);
        channel.devices.push(Box::new(Loading {
            label: "failed:no such file",
            enabled: true,
        }));
        state.lock().unwrap().channels.insert(3, channel);

        let job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(0.0));
        let error = render(&state, &job).unwrap_err().to_string();
        assert_eq!(
            error,
            "Sampler on channel 'Keys' failed to load: no such file"
        );
        assert!(!state.lock().unwrap().is_rendering());

        // Bypassed, it doesn't matter.
        state.lock().unwrap().channels.get_mut(&3).unwrap().devices[0].set_enabled(false);
        assert!(render(&state, &job).is_ok());
    }

    // ---- Clip export (spec 061) -------------------------------------------------------------

    /// Ticks per frame at 120 BPM, 960 PPQ and 48 kHz: 1920 ticks a second.
    const FRAMES_PER_TICK: usize = 25;

    /// Effect that scales its input: a stand-in for a level-changing device such as distortion.
    struct Scale(f32);

    impl AudioDevice for Scale {
        fn process_block(&mut self, inputs: &[f32], outputs: &mut [f32], sample_count: usize) {
            for (out, inp) in outputs[..sample_count * 2].iter_mut().zip(inputs) {
                *out = inp * self.0;
            }
        }
        fn set_parameter(&mut self, _: ParamId, _: ParamValue) {}
        fn get_parameter(&self, _: ParamId) -> Option<ParamValue> {
            None
        }
        fn device_id(&self) -> &str {
            "test.scale"
        }
        fn device_name(&self) -> &str {
            "Scale"
        }
        fn device_category(&self) -> DeviceCategory {
            DeviceCategory::Effect
        }
        fn device_variant(&self) -> DeviceVariant {
            DeviceVariant::BuiltIn
        }
        fn parameters(&self) -> Vec<ParamInfo> {
            Vec::new()
        }
        fn reset(&mut self) {}
        fn as_any_mut(&mut self) -> &mut dyn std::any::Any {
            self
        }
    }

    /// Effect with a long tail (a leaky integrator, like a reverb that never quite stops).
    struct Ring(f32, f32);

    impl AudioDevice for Ring {
        fn process_block(&mut self, inputs: &[f32], outputs: &mut [f32], sample_count: usize) {
            for i in 0..sample_count {
                self.0 = self.0 * 0.9999 + inputs[i * 2];
                self.1 = self.1 * 0.9999 + inputs[i * 2 + 1];
                outputs[i * 2] = self.0 * 0.01;
                outputs[i * 2 + 1] = self.1 * 0.01;
            }
        }
        fn set_parameter(&mut self, _: ParamId, _: ParamValue) {}
        fn get_parameter(&self, _: ParamId) -> Option<ParamValue> {
            None
        }
        fn device_id(&self) -> &str {
            "test.ring"
        }
        fn device_name(&self) -> &str {
            "Ring"
        }
        fn device_category(&self) -> DeviceCategory {
            DeviceCategory::Effect
        }
        fn device_variant(&self) -> DeviceVariant {
            DeviceVariant::BuiltIn
        }
        fn parameters(&self) -> Vec<ParamInfo> {
            Vec::new()
        }
        fn reset(&mut self) {
            self.0 = 0.0;
            self.1 = 0.0;
        }
        fn as_any_mut(&mut self) -> &mut dyn std::any::Any {
            self
        }
    }

    /// One audio clip instance: id, start tick, length in ticks, amplitude, sine step.
    type AudioInstance<'s> = (&'s str, Tick, Tick, f32, f32);

    /// Channel 2 (an audio channel to master) with track 1 holding one audio clip per instance.
    fn audio_project(instances: &[AudioInstance]) -> Mutex<EngineState> {
        let mut state = EngineState::default();
        state.device_sample_rate = SR;
        state.ensure_master_channel(MAX_BLOCK_FRAMES);
        state.channels.insert(
            2,
            Channel::new(2, "Audio".to_string(), MAX_BLOCK_FRAMES, SR),
        );
        let mut track = Track::new(1, 2);
        for &(id, start, length, amplitude, step) in instances {
            let clip_id = format!("clip_{id}");
            let mut clip = Clip::new(clip_id.clone(), id.to_string(), ClipType::Audio);
            let frames = length as usize * FRAMES_PER_TICK;
            clip.audio_samples = (0..frames)
                .flat_map(|i| {
                    let s = amplitude * (i as f32 * step).sin();
                    [s, s * 0.5]
                })
                .collect();
            clip.audio_channels = 2;
            clip.audio_sample_rate = SR as u32;
            clip.recorded_bpm = 120.0;
            clip.content_length_ticks = length;
            state.clips.insert(clip_id.clone(), clip);
            track
                .clip_instances
                .push(ClipInstance::new(id.to_string(), clip_id, start, length));
        }
        state.tracks.insert(1, track);
        Mutex::new(state)
    }

    /// A clip-export job for instance `id` covering `[start, end)`.
    fn solo_job(dir: &Path, name: &str, id: &str, start: Tick, end: Tick) -> RenderJob {
        let mut job = master_job(dir, name, start, end, RenderTail::Seconds(0.1));
        job.solo_instance = Some((1, id.to_string()));
        job
    }

    fn mutes(state: &Mutex<EngineState>) -> Vec<(String, bool)> {
        let state = state.lock().unwrap();
        let mut out: Vec<(String, bool)> = state.tracks[&1]
            .clip_instances
            .iter()
            .map(|i| (i.id.clone(), i.muted))
            .collect();
        out.sort();
        out
    }

    fn peak(samples: &[f32]) -> f32 {
        samples.iter().fold(0.0f32, |p, s| p.max(s.abs()))
    }

    const A: AudioInstance = ("a", 0, 1920, 0.5, 0.03);
    const B: AudioInstance = ("b", 960, 3840, 0.25, 0.11);

    #[test]
    fn solo_instance_renders_only_that_instance() {
        let dir = tempfile::tempdir().unwrap();
        let both = audio_project(&[A, B]);
        for (target, start, end) in [(A, 0, 1920), (B, 960, 4800)] {
            let soloed = read_wav(
                &render(&both, &solo_job(dir.path(), "solo", target.0, start, end)).unwrap()[0],
            );
            let alone = audio_project(&[target]);
            let expected = read_wav(
                &render(
                    &alone,
                    &master_job(dir.path(), "alone", start, end, RenderTail::Seconds(0.1)),
                )
                .unwrap()[0],
            );
            assert!(peak(&soloed) > 0.05, "{} is audible", target.0);
            assert_eq!(soloed.len(), expected.len());
            assert!(
                soloed == expected,
                "{} differs from a project holding only it",
                target.0
            );
            // REQ-003: the instance's range plus the tail.
            let frames = soloed.len() / 2;
            let expected_frames = (end - start) as usize * FRAMES_PER_TICK + 4800;
            assert!(frames.abs_diff(expected_frames) <= 1, "{frames} frames");
        }
    }

    #[test]
    fn solo_instance_plays_a_muted_instance() {
        let dir = tempfile::tempdir().unwrap();
        let state = audio_project(&[A, B]);
        state
            .lock()
            .unwrap()
            .tracks
            .get_mut(&1)
            .unwrap()
            .clip_instances[0]
            .muted = true;
        let soloed =
            read_wav(&render(&state, &solo_job(dir.path(), "solo", "a", 0, 1920)).unwrap()[0]);
        let alone = read_wav(
            &render(
                &audio_project(&[A]),
                &master_job(dir.path(), "alone", 0, 1920, RenderTail::Seconds(0.1)),
            )
            .unwrap()[0],
        );
        assert!(soloed == alone, "the muted instance plays as if unmuted");
    }

    #[test]
    fn solo_leaves_instance_mutes_unchanged() {
        let dir = tempfile::tempdir().unwrap();
        let state = audio_project(&[A, B]);
        state
            .lock()
            .unwrap()
            .tracks
            .get_mut(&1)
            .unwrap()
            .clip_instances[0]
            .muted = true;
        state.lock().unwrap().set_current_tick(777);
        let before = mutes(&state);
        render(&state, &solo_job(dir.path(), "solo", "b", 960, 4800)).unwrap();
        assert_eq!(mutes(&state), before);

        // REQ-016: a cancelled clip export hands back the same state.
        let job = solo_job(dir.path(), "cancelled", "b", 960, 4800);
        state
            .lock()
            .unwrap()
            .channels
            .get_mut(&2)
            .unwrap()
            .devices
            .push(Box::new(Canceller {
                cancel: Arc::clone(&job.cancel),
                blocks: 0,
                after: 3,
            }));
        assert_eq!(render(&state, &job), Err(RenderError::Cancelled));
        assert_eq!(mutes(&state), before);
        let guard = state.lock().unwrap();
        assert_eq!(guard.get_current_tick(), 777, "playhead restored");
        assert!(!guard.get_is_playing());
        assert!(!guard.is_rendering());
        drop(guard);
        assert!(!dir.path().join("cancelled.wav").exists());
        assert!(!dir.path().join("cancelled.wav.part").exists());
    }

    #[test]
    fn solo_of_a_missing_instance_fails() {
        let dir = tempfile::tempdir().unwrap();
        let state = audio_project(&[A]);
        let error = render(&state, &solo_job(dir.path(), "solo", "nope", 0, 1920)).unwrap_err();
        assert!(error.to_string().contains("doesn't exist"), "{error}");
        assert!(!state.lock().unwrap().is_rendering());
        assert!(!dir.path().join("solo.wav").exists());
    }

    #[test]
    fn pre_stem_is_the_clip_without_devices() {
        let dir = tempfile::tempdir().unwrap();
        let state = audio_project(&[A, B]);
        {
            let mut state = state.lock().unwrap();
            state.tracks.get_mut(&1).unwrap().clip_instances[0].gain_offset = -6.0206;
            state
                .channels
                .get_mut(&2)
                .unwrap()
                .devices
                .push(Box::new(Scale(0.25)));
        }
        let mut job = RenderJob::new("clip", 0, 1920);
        job.solo_instance = Some((1, "a".to_string()));
        job.outputs.pre_stems.push((2, dir.path().join("clip.wav")));
        let samples = read_wav(&render(&state, &job).unwrap()[0]);
        // The range stops on the frame before the end tick would fire.
        assert!((samples.len() / 2).abs_diff(1920 * FRAMES_PER_TICK) <= 1);
        // The source at half gain, untouched by the device; B is silent.
        for (i, pair) in samples.chunks_exact(2).enumerate() {
            let source = 0.5 * (i as f32 * 0.03).sin();
            assert!(
                (pair[0] - source * 0.5).abs() < 1e-4,
                "left {i}: {}",
                pair[0]
            );
            assert!(
                (pair[1] - source * 0.25).abs() < 1e-4,
                "right {i}: {}",
                pair[1]
            );
        }
    }

    #[test]
    fn track_stem_of_a_solo_matches_a_single_clip_project() {
        let dir = tempfile::tempdir().unwrap();
        let with_device = |instances: &[AudioInstance]| {
            let state = audio_project(instances);
            state
                .lock()
                .unwrap()
                .channels
                .get_mut(&2)
                .unwrap()
                .devices
                .push(Box::new(Scale(0.25)));
            state
        };
        let stem = |state: &Mutex<EngineState>, name: &str, solo: bool| {
            let mut job = RenderJob::new(name, 960, 4800);
            job.tail = RenderTail::Seconds(0.1);
            if solo {
                job.solo_instance = Some((1, "b".to_string()));
            }
            job.outputs
                .stems
                .push((2, dir.path().join(format!("{name}.wav"))));
            read_wav(&render(state, &job).unwrap()[0])
        };
        let soloed = stem(&with_device(&[A, B]), "solo", true);
        let alone = stem(&with_device(&[B]), "alone", false);
        assert!(peak(&soloed) > 0.01);
        assert!(
            soloed == alone,
            "the track stem of a solo is the clip through the channel alone"
        );
    }

    #[test]
    fn clip_after_a_loud_clip_starts_silent() {
        let dir = tempfile::tempdir().unwrap();
        // A loud clip, then a silent one right after it, through a long-ringing device.
        let quiet: AudioInstance = ("q", 1920, 1920, 0.0, 0.1);
        let state = audio_project(&[A, quiet]);
        state
            .lock()
            .unwrap()
            .channels
            .get_mut(&2)
            .unwrap()
            .devices
            .push(Box::new(Ring(0.0, 0.0)));
        // Live playback through the loud clip leaves the device ringing.
        {
            let (status_tx, _status_rx) = crossbeam::channel::unbounded();
            let mut state = state.lock().unwrap();
            state.set_current_tick(0);
            state.set_is_playing(true);
            let mut out = vec![0.0; 1024];
            for _ in 0..80 {
                for channel in state.channels.values_mut() {
                    channel.clear_buffers();
                }
                process_audio(&mut state, 512, SR, Instant::now());
                mix_and_output(&mut state, &mut out, 2, 512, &status_tx);
            }
            assert!(peak(&out) > 0.01, "the device rings");
            state.set_is_playing(false);
        }
        let samples =
            read_wav(&render(&state, &solo_job(dir.path(), "q", "q", 1920, 3840)).unwrap()[0]);
        assert!(
            samples.iter().all(|&s| s == 0.0),
            "the earlier clip's tail leaked in"
        );
    }

    #[test]
    fn solo_until_silent_runs_past_the_clip() {
        let dir = tempfile::tempdir().unwrap();
        let state = audio_project(&[A]);
        state
            .lock()
            .unwrap()
            .channels
            .get_mut(&2)
            .unwrap()
            .devices
            .push(Box::new(Ring(0.0, 0.0)));
        let mut job = solo_job(dir.path(), "ring", "a", 0, 1920);
        job.tail = RenderTail::UntilSilent { max_seconds: 30.0 };
        let samples = read_wav(&render(&state, &job).unwrap()[0]);
        let frames = samples.len() / 2;
        let clip_frames = 1920 * FRAMES_PER_TICK;
        let hold = (SILENCE_HOLD.as_secs_f32() * SR) as usize;
        assert!(
            frames > clip_frames + hold,
            "{frames} frames: the tail was cut at the clip end"
        );
        assert!(frames < clip_frames + 30 * SR as usize, "never went silent");
    }

    #[test]
    fn master_export_with_mono_writes_one_channel() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let stereo = master_job(dir.path(), "stereo", 0, BAR, RenderTail::Seconds(0.25));
        let stereo_frames = read_wav(&render(&state, &stereo).unwrap()[0]).len() / 2;

        let mut job = master_job(dir.path(), "mono", 0, BAR, RenderTail::Seconds(0.25));
        job.outputs
            .stems
            .push((2, dir.path().join("mono_stem.wav")));
        job.outputs.post.mono = true;
        job.outputs.format = crate::audio::render::WavFormat::Int16;
        let outputs = render(&state, &job).unwrap();
        assert_eq!(outputs.len(), 2);
        for path in &outputs {
            let reader = hound::WavReader::open(path).unwrap();
            assert_eq!(reader.spec().channels, 1);
            assert_eq!(reader.spec().bits_per_sample, 16);
            assert_eq!(reader.duration() as usize, stereo_frames);
            assert!(!Path::new(&format!("{}.render.part", path.display())).exists());
        }
    }

    #[test]
    fn cancel_with_file_options_leaves_no_file() {
        let dir = tempfile::tempdir().unwrap();
        let state = project(&[(0, 960, 60)], BAR);
        let mut job = master_job(dir.path(), "mix", 0, BAR, RenderTail::Seconds(0.0));
        job.outputs.post.normalize_db = Some(-1.0);
        // Cancel arrives near the end of the range; neither the intermediate nor a final file stays.
        state
            .lock()
            .unwrap()
            .channels
            .get_mut(&2)
            .unwrap()
            .devices
            .push(Box::new(Canceller {
                cancel: Arc::clone(&job.cancel),
                blocks: 0,
                after: BAR as usize * FRAMES_PER_TICK / DEFAULT_BLOCK_FRAMES,
            }));
        assert_eq!(render(&state, &job), Err(RenderError::Cancelled));
        let left: Vec<_> = std::fs::read_dir(dir.path()).unwrap().collect();
        assert!(left.is_empty(), "files left behind: {left:?}");
    }

    #[test]
    fn transport_commands_are_ignored_while_rendering() {
        use crate::audio::commands::{process_command, AudioCommand, CommandEffects};
        let mut effects = CommandEffects::default();
        let mut state = EngineState::default();
        state.rendering.store(true, Ordering::Release);
        process_command(&mut state, AudioCommand::Play, 64, &mut effects);
        assert!(effects.statuses.is_empty());
        assert!(!state.get_is_playing());
        process_command(&mut state, AudioCommand::Seek(960), 64, &mut effects);
        assert_eq!(state.get_current_tick(), 0);
    }
}
