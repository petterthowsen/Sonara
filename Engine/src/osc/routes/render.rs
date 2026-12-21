//! Render routes: `/render/*`.

use anyhow::Result;
use rosc::OscType;
use tracing::warn;

use super::RouteCtx;
use crate::audio::AudioCommand;
use crate::audio::EngineStatus;
use crate::osc::parse::Args;
use crate::osc::status::send_status;

/// Handle render routes: `/render/*`. Returns false for an address this area doesn't
/// know, so the caller can try the next area or report an unknown address.
pub(super) fn route(parts: &[&str], args: &[OscType], cx: &mut RouteCtx) -> Result<bool> {
    match parts {
        ["render", "start"] => match parse_render_start(args) {
            Ok(job) => cx.commands.send(AudioCommand::StartRender(job))?,
            Err(e) => {
                warn!("Rejecting /render/start: {}", e);
                let job_id = match args.first() {
                    Some(OscType::String(id)) => id.clone(),
                    _ => String::new(),
                };
                send_status(
                    &cx.server.socket,
                    cx.server.client_port,
                    EngineStatus::RenderFailed {
                        job_id,
                        error: format!("invalid /render/start: {}", e),
                    },
                );
            }
        },
        ["render", "analyze"] => match parse_render_analyze(args) {
            Ok(job) => cx.commands.send(AudioCommand::StartRender(job))?,
            Err(e) => {
                warn!("Rejecting /render/analyze: {}", e);
                let job_id = match args.first() {
                    Some(OscType::String(id)) => id.clone(),
                    _ => String::new(),
                };
                send_status(
                    &cx.server.socket,
                    cx.server.client_port,
                    EngineStatus::RenderFailed {
                        job_id,
                        error: format!("invalid /render/analyze: {}", e),
                    },
                );
            }
        },
        ["render", "cancel"] => {
            cx.commands.send(AudioCommand::CancelRender {
                job_id: Args::new(cx.addr, args).string(0)?.to_string(),
            })?;
        }
        _ => return Ok(false),
    }
    Ok(true)
}

/// Parse `/render/start <job_id:s> <start_tick:i> <end_tick:i> <tail_seconds:f>
/// <until_silent:i> <master_path:s> <bit_depth:i> <sample_rate:i> <block_frames:i>
/// [<channel_id:i> <stem_path:s>]* [option group]*`. An empty master path writes no master; a
/// sample rate or block size of 0 uses the default. The job itself is validated by the render
/// worker.
///
/// Option groups (spec 061) follow the stem pairs, in any order; a stem pair starts with an int
/// and a group with its key string, so a message without groups parses as before. Each group
/// appears at most once except `pre_stem`:
/// - `"solo_instance" <track_id:i> <instance_id:s>`: only this clip instance plays (even muted)
/// - `"pre_stem" <channel_id:i> <path:s>`: the channel's audio before devices, fader and pan
/// - `"normalize" <target_db:f>`: scale each file so its sample peak is `target_db` dBFS
/// - `"mono" <on:i>`: one channel, `(L + R) / 2`
/// - `"trim_silence" <on:i>`: drop leading and trailing audio below −60 dBFS
fn parse_render_start(args: &[OscType]) -> Result<crate::audio::render::RenderJob, String> {
    use crate::audio::render::{RenderJob, RenderTail, WavFormat, DEFAULT_BLOCK_FRAMES};

    let tick = |arg: &OscType| match arg {
        OscType::Int(value) => Some(*value as i64),
        OscType::Long(value) => Some(*value),
        _ => None,
    };
    let [OscType::String(job_id), start, end, OscType::Float(tail_seconds), OscType::Int(until_silent), OscType::String(master), OscType::Int(bit_depth), OscType::Int(sample_rate), OscType::Int(block_frames), stems @ ..] =
        args
    else {
        return Err(format!(
            "expected (job_id:s, start_tick:i, end_tick:i, tail_seconds:f, until_silent:i, \
             master_path:s, bit_depth:i, sample_rate:i, block_frames:i, [channel_id:i, \
             stem_path:s]*), got {:?}",
            args
        ));
    };
    let (Some(start_tick), Some(end_tick)) = (tick(start), tick(end)) else {
        return Err("start_tick and end_tick must be integers".to_string());
    };
    if job_id.is_empty() {
        return Err("the job id is empty".to_string());
    }
    let mut job = RenderJob::new(job_id.clone(), start_tick, end_tick);
    job.tail = if *until_silent != 0 {
        RenderTail::UntilSilent {
            max_seconds: *tail_seconds,
        }
    } else {
        RenderTail::Seconds(*tail_seconds)
    };
    job.outputs.format = WavFormat::from_bits(*bit_depth)
        .ok_or_else(|| format!("bit depth {} isn't 16, 24 or 32", bit_depth))?;
    job.outputs.master = (!master.is_empty()).then(|| master.into());
    job.sample_rate = (*sample_rate).max(0) as u32;
    job.block_frames = if *block_frames > 0 {
        *block_frames as usize
    } else {
        DEFAULT_BLOCK_FRAMES
    };
    let mut rest = stems;
    while let [OscType::Int(_), ..] = rest {
        let [OscType::Int(channel_id), OscType::String(path), tail @ ..] = rest else {
            return Err("stems must be (channel_id:i, stem_path:s) pairs".to_string());
        };
        if *channel_id <= 0 {
            return Err(format!("invalid stem channel {}", channel_id));
        }
        job.outputs.stems.push((*channel_id as usize, path.into()));
        rest = tail;
    }
    parse_render_options(rest, &mut job)?;
    Ok(job)
}

/// Parse the option groups after the stem pairs of `/render/start` into `job`.
fn parse_render_options(
    mut args: &[OscType],
    job: &mut crate::audio::render::RenderJob,
) -> Result<(), String> {
    let mut seen: Vec<&str> = Vec::new();
    let flag = |arg: &OscType| match arg {
        OscType::Int(value) => Some(*value != 0),
        OscType::Bool(value) => Some(*value),
        _ => None,
    };
    while let Some(first) = args.first() {
        let OscType::String(key) = first else {
            return Err(format!(
                "expected an option name or a (channel_id:i, stem_path:s) pair, got {:?}",
                first
            ));
        };
        let key = key.as_str();
        if key != "pre_stem" && seen.contains(&key) {
            return Err(format!("option '{}' is given twice", key));
        }
        let arity = match key {
            "solo_instance" | "pre_stem" => 2,
            "normalize" | "mono" | "trim_silence" => 1,
            other => return Err(format!("unknown option '{}'", other)),
        };
        let Some(values) = args.get(1..1 + arity) else {
            return Err(format!("option '{}' needs {} argument(s)", key, arity));
        };
        match (key, values) {
            ("solo_instance", [OscType::Int(track_id), OscType::String(instance_id)])
                if *track_id >= 0 && !instance_id.is_empty() =>
            {
                job.solo_instance = Some((*track_id as usize, instance_id.clone()));
            }
            ("pre_stem", [OscType::Int(channel_id), OscType::String(path)]) if *channel_id > 0 => {
                job.outputs
                    .pre_stems
                    .push((*channel_id as usize, path.into()));
            }
            ("normalize", [value]) => {
                job.outputs.post.normalize_db = Some(match value {
                    OscType::Float(db) => *db,
                    OscType::Double(db) => *db as f32,
                    OscType::Int(db) => *db as f32,
                    other => return Err(format!("normalize needs a dB value, got {:?}", other)),
                });
            }
            ("mono", [value]) => {
                job.outputs.post.mono =
                    flag(value).ok_or_else(|| format!("mono needs an int, got {:?}", value))?;
            }
            ("trim_silence", [value]) => {
                job.outputs.post.trim_silence = flag(value)
                    .ok_or_else(|| format!("trim_silence needs an int, got {:?}", value))?;
            }
            ("solo_instance", _) => {
                return Err(format!(
                    "solo_instance needs (track_id:i, instance_id:s), got {:?}",
                    values
                ))
            }
            _ => {
                return Err(format!(
                    "pre_stem needs (channel_id:i, path:s) with a channel above 0, got {:?}",
                    values
                ))
            }
        }
        seen.push(key);
        args = &args[1 + arity..];
    }
    Ok(())
}

/// Parse `/render/analyze <job_id:s> <start_tick:i> <end_tick:i> <resolution:s> <pre_roll_ticks:i>
/// <result_path:s> <all_channels:i> [<channel_id:i>]*`. Resolution is "bar" or "beat"; a
/// negative pre-roll renders from tick 0. The master is always analyzed, plus every channel when
/// `all_channels` is non-zero, else the listed ones. Writes no WAV; `/render/done` carries the
/// result path.
fn parse_render_analyze(args: &[OscType]) -> Result<crate::audio::render::RenderJob, String> {
    use crate::audio::analysis::Resolution;
    use crate::audio::render::{AnalysisSpec, AnalysisTaps, PreRoll, RenderJob};

    let tick = |arg: &OscType| match arg {
        OscType::Int(value) => Some(*value as i64),
        OscType::Long(value) => Some(*value),
        _ => None,
    };
    let [OscType::String(job_id), start, end, OscType::String(resolution), pre_roll, OscType::String(path), OscType::Int(all), channels @ ..] =
        args
    else {
        return Err(format!(
            "expected (job_id:s, start_tick:i, end_tick:i, resolution:s, pre_roll_ticks:i, \
             result_path:s, all_channels:i, [channel_id:i]*), got {:?}",
            args
        ));
    };
    let (Some(start_tick), Some(end_tick), Some(pre_roll)) =
        (tick(start), tick(end), tick(pre_roll))
    else {
        return Err("start_tick, end_tick and pre_roll_ticks must be integers".to_string());
    };
    if job_id.is_empty() {
        return Err("the job id is empty".to_string());
    }
    let resolution = match resolution.as_str() {
        "bar" => Resolution::Bar,
        "beat" => Resolution::Beat,
        other => return Err(format!("resolution '{}' isn't bar or beat", other)),
    };
    let taps = if *all != 0 {
        AnalysisTaps::All
    } else {
        let mut ids = Vec::with_capacity(channels.len());
        for arg in channels {
            match arg {
                OscType::Int(id) if *id > 0 => ids.push(*id as usize),
                other => return Err(format!("invalid channel id {:?}", other)),
            }
        }
        AnalysisTaps::Channels(ids)
    };
    let mut job = RenderJob::new(job_id.clone(), start_tick, end_tick);
    job.analysis = Some(AnalysisSpec {
        taps,
        resolution,
        pre_roll: if pre_roll < 0 {
            PreRoll::FromStart
        } else {
            PreRoll::Ticks(pre_roll)
        },
        path: path.into(),
    });
    Ok(job)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::osc::parse::test_support::string;

    #[test]
    fn render_analyze_parses() {
        use crate::audio::analysis::Resolution;
        use crate::audio::render::{AnalysisTaps, PreRoll};
        let mut args = vec![
            string("a1"),
            OscType::Int(3840),
            OscType::Int(7680),
            string("beat"),
            OscType::Int(-1),
            string("/tmp/a.json"),
            OscType::Int(0),
            OscType::Int(3),
            OscType::Int(4),
        ];
        let job = parse_render_analyze(&args).unwrap();
        let spec = job.analysis.as_ref().unwrap();
        assert_eq!((job.start_tick, job.end_tick), (3840, 7680));
        assert_eq!(spec.resolution, Resolution::Beat);
        assert_eq!(spec.pre_roll, PreRoll::FromStart);
        assert_eq!(spec.taps, AnalysisTaps::Channels(vec![3, 4]));
        assert_eq!(spec.path, std::path::PathBuf::from("/tmp/a.json"));
        assert_eq!(job.render_start_tick(), 0);
        assert!(job.validate(48_000).is_ok());

        args[4] = OscType::Int(960);
        args[6] = OscType::Int(1);
        let job = parse_render_analyze(&args).unwrap();
        assert_eq!(job.analysis.as_ref().unwrap().taps, AnalysisTaps::All);
        assert_eq!(job.render_start_tick(), 2880);

        args[3] = string("minute");
        assert!(parse_render_analyze(&args).is_err());
        assert!(parse_render_analyze(&args[..5]).is_err());
    }

    #[test]
    fn render_start_parses() {
        use crate::audio::render::{RenderTail, WavFormat};
        let mut args = vec![
            string("job1"),
            OscType::Int(0),
            OscType::Long(7680),
            OscType::Float(4.0),
            OscType::Int(1),
            string("/tmp/mix.wav"),
            OscType::Int(24),
            OscType::Int(0),
            OscType::Int(0),
            OscType::Int(3),
            string("/tmp/bass.wav"),
        ];
        let job = parse_render_start(&args).unwrap();
        assert_eq!(job.job_id, "job1");
        assert_eq!((job.start_tick, job.end_tick), (0, 7680));
        assert_eq!(job.tail, RenderTail::UntilSilent { max_seconds: 4.0 });
        assert_eq!(job.outputs.format, WavFormat::Int24);
        assert_eq!(job.outputs.master.as_deref(), Some("/tmp/mix.wav".as_ref()));
        assert_eq!(job.outputs.stems, vec![(3, "/tmp/bass.wav".into())]);
        assert_eq!(job.block_frames, crate::audio::render::DEFAULT_BLOCK_FRAMES);

        // No master, fixed tail
        args[4] = OscType::Int(0);
        args[5] = string("");
        let job = parse_render_start(&args).unwrap();
        assert_eq!(job.tail, RenderTail::Seconds(4.0));
        assert!(job.outputs.master.is_none());

        args[6] = OscType::Int(8);
        assert!(parse_render_start(&args).unwrap_err().contains("bit depth"));
        args[6] = OscType::Int(16);
        args.pop();
        assert!(parse_render_start(&args).unwrap_err().contains("pairs"));
        assert!(parse_render_start(&args[..4]).is_err());
    }

    fn base_start_args() -> Vec<OscType> {
        vec![
            string("job1"),
            OscType::Int(960),
            OscType::Int(1920),
            OscType::Float(0.0),
            OscType::Int(0),
            string(""),
            OscType::Int(16),
            OscType::Int(0),
            OscType::Int(0),
        ]
    }

    #[test]
    fn render_start_parses_option_groups() {
        let mut args = base_start_args();
        args.extend([
            OscType::Int(2),
            string("/tmp/stem.wav"),
            string("pre_stem"),
            OscType::Int(3),
            string("/tmp/clip_a.wav"),
            string("solo_instance"),
            OscType::Int(7),
            string("inst_9"),
            string("normalize"),
            OscType::Float(-1.5),
            string("mono"),
            OscType::Int(1),
            string("trim_silence"),
            OscType::Int(0),
            string("pre_stem"),
            OscType::Int(4),
            string("/tmp/clip_b.wav"),
        ]);
        let job = parse_render_start(&args).unwrap();
        assert_eq!(job.outputs.stems, vec![(2, "/tmp/stem.wav".into())]);
        assert_eq!(
            job.outputs.pre_stems,
            vec![(3, "/tmp/clip_a.wav".into()), (4, "/tmp/clip_b.wav".into())]
        );
        assert_eq!(job.solo_instance, Some((7, "inst_9".to_string())));
        assert_eq!(job.outputs.post.normalize_db, Some(-1.5));
        assert!(job.outputs.post.mono);
        assert!(!job.outputs.post.trim_silence);
        assert!(job.validate(48_000).is_ok());
    }

    #[test]
    fn render_start_without_options_is_unchanged() {
        let mut args = base_start_args();
        args.extend([OscType::Int(2), string("/tmp/stem.wav")]);
        let job = parse_render_start(&args).unwrap();
        assert!(job.solo_instance.is_none());
        assert!(job.outputs.pre_stems.is_empty());
        assert!(job.outputs.post.is_noop());
        assert_eq!(job.outputs.stems.len(), 1);
    }

    #[test]
    fn render_start_rejects_unknown_option() {
        let mut args = base_start_args();
        args.extend([string("reverse"), OscType::Int(1)]);
        assert!(parse_render_start(&args)
            .unwrap_err()
            .contains("unknown option 'reverse'"));

        let mut args = base_start_args();
        args.extend([string("normalize")]);
        assert!(parse_render_start(&args).unwrap_err().contains("argument"));

        let mut args = base_start_args();
        args.extend([
            string("mono"),
            OscType::Int(1),
            string("mono"),
            OscType::Int(0),
        ]);
        assert!(parse_render_start(&args).unwrap_err().contains("twice"));

        let mut args = base_start_args();
        args.extend([string("solo_instance"), string("x"), OscType::Int(1)]);
        assert!(parse_render_start(&args)
            .unwrap_err()
            .contains("solo_instance"));

        let mut args = base_start_args();
        args.extend([string("pre_stem"), OscType::Int(0), string("/tmp/x.wav")]);
        assert!(parse_render_start(&args).unwrap_err().contains("pre_stem"));
    }
}
