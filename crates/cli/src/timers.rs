use anyhow::{Result, bail};
use clap::{ArgGroup, Args, Subcommand};
use livepresenter_api::audio::FadeMs;
use livepresenter_api::client::Client;
use livepresenter_api::library::{Label, PlaylistId, PlaylistPlace, TimerId};
use livepresenter_api::timers::{
    AtZero, ClockTime, CountdownSeconds, Overrun, Timer, TimerKind, TimerRef,
};
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Subcommand)]
pub enum TimerAction {
    /// List the stored timers as JSON
    List,
    /// Store a timer, such as `timer add main "Main" --countdown 5:00`
    Add(TimerArgs),
    /// Replace a stored timer's name and setting; a started one keeps its old setting until reset
    Update(TimerArgs),
    /// Delete a stored timer, taking it off the stage
    Delete { id: String },
    /// Start a timer, or carry a stopped one on from where it was
    Start { id: String },
    /// Hold a countdown or count-up where it is
    Stop { id: String },
    /// Take a timer off the stage; started again, it runs from its start
    Reset { id: String },
}

#[derive(Debug, Args)]
#[command(group(ArgGroup::new("kind").required(true)))]
pub struct TimerArgs {
    id: String,
    name: String,
    /// Count down from this long, as seconds, M:SS or H:MM:SS
    #[arg(long, value_name = "LENGTH", group = "kind")]
    countdown: Option<String>,
    /// Count up from zero
    #[arg(long, group = "kind")]
    count_up: bool,
    /// Count down to this time of day, as HH:MM on a 24-hour clock
    #[arg(long, value_name = "HH:MM", group = "kind")]
    at: Option<String>,
    /// At zero, put this playlist's item up, as PLAYLIST or PLAYLIST:ITEM counting from 0
    #[arg(long, value_name = "PLAYLIST[:ITEM]")]
    then_go: Option<String>,
    /// At zero, fade the walk-in music out over this many milliseconds
    #[arg(long, value_name = "MS")]
    fade_music: Option<u32>,
    /// At zero, put the playlist's next item up when this timer's own playlist item is live
    #[arg(long)]
    then_next: bool,
    /// Stop at 0:00 rather than count on past zero in red
    #[arg(long)]
    stop_at_zero: bool,
}

pub fn run(action: TimerAction, client: &Client) -> Result<String> {
    let live = |command: fn(TimerRef) -> LiveCmd, id: String| -> Result<String> {
        let command = command(TimerRef {
            timer: TimerId::try_from(id)?,
        });
        Ok(serde_json::to_string(
            &client.send(&Command::Live(command))?,
        )?)
    };
    Ok(match action {
        TimerAction::List => serde_json::to_string(&client.timers()?)?,
        TimerAction::Add(args) => serde_json::to_string(&client.timer_add(&timer(args)?)?)?,
        TimerAction::Update(args) => serde_json::to_string(&client.timer_update(&timer(args)?)?)?,
        TimerAction::Delete { id } => {
            serde_json::to_string(&client.timer_delete(&TimerId::try_from(id)?)?)?
        }
        TimerAction::Start { id } => live(LiveCmd::StartTimer, id)?,
        TimerAction::Stop { id } => live(LiveCmd::StopTimer, id)?,
        TimerAction::Reset { id } => live(LiveCmd::ResetTimer, id)?,
    })
}

fn timer(args: TimerArgs) -> Result<Timer> {
    let kind = match (args.countdown, args.count_up, args.at) {
        (Some(length), false, None) => TimerKind::Countdown {
            seconds: CountdownSeconds::try_from(seconds_of(&length)?)?,
        },
        (None, true, None) => TimerKind::CountUp {},
        (None, false, Some(at)) => TimerKind::TimeOfDay {
            at: ClockTime::try_from(at)?,
        },
        _ => bail!("give one of --countdown, --count-up or --at"),
    };
    let go = args
        .then_go
        .map(|place| -> Result<PlaylistPlace> {
            let (playlist, at) = place.split_once(':').unwrap_or((&place, "0"));
            Ok(PlaylistPlace {
                playlist: PlaylistId::try_from(playlist.to_owned())?,
                at: at.parse()?,
            })
        })
        .transpose()?;
    let fade_music_ms = args.fade_music.map(FadeMs::try_from).transpose()?;
    let at_zero = (go.is_some() || fade_music_ms.is_some() || args.then_next).then_some(AtZero {
        go,
        item: None,
        fade_music_ms,
        next: args.then_next,
    });
    Ok(Timer {
        id: TimerId::try_from(args.id)?,
        name: Label::try_from(args.name)?,
        kind,
        at_zero,
        overrun: if args.stop_at_zero {
            Overrun::Stop
        } else {
            Overrun::CountOn
        },
    })
}

/// Seconds from `90`, `1:30` or `1:01:30`.
fn seconds_of(length: &str) -> Result<u32> {
    let parts: Vec<&str> = length.split(':').collect();
    let mut total = (parts.len() <= 3).then_some(0u32);
    for (index, part) in parts.iter().enumerate() {
        let value = part
            .parse::<u32>()
            .ok()
            .filter(|_| part.bytes().all(|byte| byte.is_ascii_digit()))
            .filter(|value| index == 0 || (part.len() == 2 && *value < 60));
        total = total
            .zip(value)
            .and_then(|(total, value)| total.checked_mul(60)?.checked_add(value));
    }
    total.ok_or_else(|| anyhow::anyhow!("a countdown is seconds, M:SS or H:MM:SS"))
}
