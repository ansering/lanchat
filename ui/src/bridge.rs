use egui::Context;
use serde::Deserialize;
use serde_json::{Value, json};
use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Write};
use std::os::windows::process::CommandExt;
use std::path::PathBuf;
use std::process::{self, Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread;

include!(concat!(env!("OUT_DIR"), "/embedded_runtime.rs"));

#[derive(Deserialize)]
pub struct Event {
    pub attempt: u64,
    #[serde(flatten)]
    pub body: Body,
}

#[derive(Deserialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum Body {
    LoginOk {
        username: String,
    },
    Users {
        users: Vec<String>,
    },
    Message {
        conversation: String,
        from: String,
        text: String,
    },
    Notice {
        text: String,
    },
    Error {
        message: String,
    },
    Disconnected {
        message: String,
    },
}

pub struct Bridge {
    child: Child,
    commands: Sender<Value>,
    pub events: Receiver<Result<Event, String>>,
}

fn ensure_bridge_executable() -> io::Result<PathBuf> {
    let beside_ui = env::current_exe()?.with_file_name("main.exe");
    if beside_ui.is_file() {
        return Ok(beside_ui);
    }

    let base = env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir)
        .join("LanChat")
        .join(format!("runtime-{EMBEDDED_HASH}"));
    fs::create_dir_all(&base)?;

    let pid = process::id();
    for (name, bytes) in EMBEDDED_FILES {
        let dest = base.join(name);
        let ready = fs::metadata(&dest)
            .map(|m| m.len() == bytes.len() as u64)
            .unwrap_or(false);
        if !ready {
            let tmp = base.join(format!("{name}.tmp.{pid}"));
            fs::write(&tmp, bytes)?;
            if fs::rename(&tmp, &dest).is_err() {
                let _ = fs::remove_file(&tmp);
                if !dest.is_file() {
                    return Err(io::Error::new(
                        io::ErrorKind::Other,
                        format!("无法释放运行库文件 {name}"),
                    ));
                }
            }
        }
    }

    Ok(base.join("main.exe"))
}

impl Bridge {
    pub fn start(ctx: Context) -> io::Result<Self> {
        let program = ensure_bridge_executable()?;
        let mut child = Command::new(program)
            .arg("bridge")
            .creation_flags(0x08000000)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let mut input = child.stdin.take().unwrap();
        let output = child.stdout.take().unwrap();
        let (commands, pending) = mpsc::channel::<Value>();
        let (incoming, events) = mpsc::channel();
        thread::spawn(move || {
            for cmd in pending {
                if writeln!(input, "{cmd}").is_err() || cmd["cmd"] == "quit" {
                    break;
                }
            }
        });
        thread::spawn(move || {
            for line in BufReader::new(output).lines() {
                let event = line.map_err(|e| e.to_string()).and_then(|s| {
                    serde_json::from_str(&s).map_err(|e| format!("无法读取客户端事件：{e}"))
                });
                if incoming.send(event).is_err() {
                    return;
                }
                ctx.request_repaint();
            }
            let _ = incoming.send(Err("仓颉客户端已退出，请重新打开窗口".into()));
            ctx.request_repaint();
        });
        Ok(Self {
            child,
            commands,
            events,
        })
    }

    pub fn send(&self, command: Value) -> Result<(), String> {
        self.commands
            .send(command)
            .map_err(|_| "无法联系仓颉客户端".into())
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        let _ = self.commands.send(json!({"cmd": "quit"}));
        let _ = self.child.wait();
    }
}
