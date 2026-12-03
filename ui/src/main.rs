#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod bridge;
use bridge::{Body, Bridge};
use egui::{Align, Color32, Frame, Layout, RichText, ScrollArea, TextEdit, Ui};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::{env, fs};

const TEAL: Color32 = Color32::from_rgb(15, 102, 101);
const MUTED: Color32 = Color32::from_rgb(77, 95, 104);
const PAPER: Color32 = Color32::from_rgb(247, 249, 248);

fn panel(color: Color32, margin: i8) -> Frame {
    Frame::new().fill(color).inner_margin(margin)
}

fn setup(ctx: &egui::Context) {
    let mut fonts = egui::FontDefinitions::default();
    let directory = std::path::Path::new(r"C:\Windows\Fonts");
    for file in ["msyh.ttc", "msyh.ttf", "simhei.ttf", "simsun.ttc"] {
        if let Ok(bytes) = fs::read(directory.join(file)) {
            fonts
                .font_data
                .insert("Chinese".into(), egui::FontData::from_owned(bytes).into());
            for family in fonts.families.values_mut() {
                family.push("Chinese".into());
            }
            break;
        }
    }
    ctx.set_fonts(fonts);
    ctx.set_visuals(egui::Visuals::light());
}

#[derive(PartialEq)]
enum Screen {
    Login,
    Connecting,
    Chat,
}

enum Entry {
    Notice(String),
    Message { from: String, text: String },
}

struct Chat {
    bridge: Bridge,
    screen: Screen,
    attempt: u64,
    host: String,
    port: String,
    username: String,
    password: String,
    selected: String,
    online: BTreeSet<String>,
    history: BTreeMap<String, Vec<Entry>>,
    unread: BTreeMap<String, usize>,
    draft: String,
    status: String,
}

impl Chat {
    fn new(cc: &eframe::CreationContext<'_>) -> std::io::Result<Self> {
        setup(&cc.egui_ctx);
        let mut args = env::args().skip(1);
        Ok(Self {
            bridge: Bridge::start(cc.egui_ctx.clone())?,
            screen: Screen::Login,
            attempt: 0,
            host: args.next().unwrap_or_else(|| "127.0.0.1".into()),
            port: args.next().unwrap_or_else(|| "9000".into()),
            username: String::new(),
            password: String::new(),
            selected: String::new(),
            online: BTreeSet::new(),
            history: BTreeMap::new(),
            unread: BTreeMap::new(),
            draft: String::new(),
            status: String::new(),
        })
    }

    fn command(&mut self, value: Value) -> bool {
        match self.bridge.send(value) {
            Ok(()) => true,
            Err(msg) => {
                self.status = msg;
                false
            }
        }
    }

    fn login(&mut self) {
        let Ok(port @ 1..=65535) = self.port.trim().parse::<u16>() else {
            self.status = "端口必须在 1–65535 之间".into();
            return;
        };
        if self.host.trim().is_empty() {
            self.status = "请输入服务器地址".into();
            return;
        }
        if !(3..=16).contains(&self.username.len())
            || !self
                .username
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
        {
            self.status = "用户名须为 3–16 位字母、数字或下划线".into();
            return;
        }
        if !(6..=64).contains(&self.password.chars().count()) {
            self.status = "密码须为 6–64 个字符".into();
            return;
        }
        if self.command(json!({"cmd":"login","host":self.host.trim(),"port":port,
            "username":self.username,"password":self.password}))
        {
            self.attempt += 1;
            self.screen = Screen::Connecting;
            self.status.clear();
        }
    }

    fn send_message(&mut self) {
        if self.draft.trim().is_empty()
            || self.draft.chars().count() > 2000
            || self
                .draft
                .chars()
                .any(|c| c < ' ' && !matches!(c, '\r' | '\n' | '\t'))
        {
            self.status = "消息须为 1–2000 个字符，不能全为空白或含无效控制字符".into();
            return;
        }
        if !self.selected.is_empty() && !self.online.contains(&self.selected) {
            self.status = "对方当前离线".into();
            return;
        }
        if self.command(json!({"cmd":"send","conversation":self.selected,"text":self.draft})) {
            self.draft.clear();
            self.status.clear();
        }
    }

    fn append(&mut self, peer: String, entry: Entry) {
        if peer != self.selected {
            *self.unread.entry(peer.clone()).or_default() += 1;
        }
        self.history.entry(peer).or_default().push(entry);
    }

    fn receive(&mut self) {
        while let Ok(result) = self.bridge.events.try_recv() {
            let event = match result {
                Ok(event) if event.attempt == self.attempt => event.body,
                Ok(_) => continue,
                Err(message) => Body::Disconnected { message },
            };
            match event {
                Body::LoginOk { username } => {
                    self.username = username;
                    self.password.clear();
                    self.selected.clear();
                    self.history.clear();
                    self.unread.clear();
                    self.online.clear();
                    self.draft.clear();
                    self.status.clear();
                    self.screen = Screen::Chat;
                }
                Body::Users { users } => self.online = users.into_iter().collect(),
                Body::Message {
                    conversation,
                    from,
                    text,
                } => self.append(conversation, Entry::Message { from, text }),
                Body::Notice { text } => self.append(String::new(), Entry::Notice(text)),
                Body::Error { message } => self.status = message,
                Body::Disconnected { message } => {
                    self.screen = Screen::Login;
                    self.status = message;
                }
            }
        }
    }

    fn login_screen(&mut self, ui: &mut Ui) {
        egui::CentralPanel::default()
            .frame(panel(PAPER, 20))
            .show(ui, |ui| {
                ui.add_space((ui.available_height() - 415.0).max(0.0) / 2.0);
                ui.vertical_centered(|ui| {
                    Frame::new()
                        .fill(Color32::WHITE)
                        .inner_margin(24)
                        .corner_radius(12)
                        .show(ui, |ui| {
                            ui.set_width(304.0);
                            ui.with_layout(Layout::top_down(Align::Min), |ui| {
                                ui.label(RichText::new("LAN Chat").size(31.0).strong().color(TEAL));
                                ui.add_space(12.0);
                                let waiting = self.screen == Screen::Connecting;
                                ui.add_enabled_ui(!waiting, |ui| {
                                    let mut submit = false;
                                    for (label, field, password, credential) in [
                                        ("服务器地址", &mut self.host, false, false),
                                        ("端口", &mut self.port, false, false),
                                        ("用户名", &mut self.username, false, true),
                                        ("密码", &mut self.password, true, true),
                                    ] {
                                        ui.label(label);
                                        let response = ui.add(
                                            TextEdit::singleline(field)
                                                .password(password)
                                                .desired_width(f32::INFINITY),
                                        );
                                        submit |= credential
                                            && response.lost_focus()
                                            && ui.input(|i| i.key_pressed(egui::Key::Enter));
                                        ui.add_space(4.0);
                                    }
                                    let title = if waiting { "正在连接…" } else { "登录" };
                                    if ui
                                        .add_sized(
                                            [ui.available_width(), 32.0],
                                            egui::Button::new(
                                                RichText::new(title).color(Color32::WHITE),
                                            )
                                            .fill(TEAL),
                                        )
                                        .clicked()
                                        || submit
                                    {
                                        self.login();
                                    }
                                });
                                if !self.status.is_empty() {
                                    ui.colored_label(MUTED, &self.status);
                                }
                            });
                        });
                });
            });
    }

    fn conversation(&mut self, ui: &mut Ui, peer: &str, mut label: String) {
        if let Some(n) = self.unread.get(peer) {
            label.push_str(&format!("  [{n}]"));
        }
        if ui.selectable_label(self.selected == peer, label).clicked() {
            self.selected = peer.to_owned();
            self.unread.remove(peer);
            self.status.clear();
        }
    }

    fn chat_screen(&mut self, ui: &mut Ui) {
        egui::Panel::top("header")
            .frame(panel(Color32::WHITE, 12))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    let title = if self.selected.is_empty() {
                        "# general".into()
                    } else {
                        format!("私信 · {}", self.selected)
                    };
                    ui.label(RichText::new(title).size(20.0).strong().color(TEAL));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.button("断开连接").clicked() {
                            self.command(json!({"cmd":"disconnect"}));
                        }
                        ui.label(format!("已连接 · {}", self.username));
                    });
                });
            });
        egui::Panel::left("conversations")
            .exact_size(176.0)
            .frame(panel(PAPER, 12))
            .show(ui, |ui| {
                self.conversation(ui, "", "# general".into());
                ui.separator();
                ui.label(RichText::new("联系人").small().color(MUTED));
                let mut peers = self.online.clone();
                peers.extend(self.history.keys().filter(|s| !s.is_empty()).cloned());
                ScrollArea::vertical().show(ui, |ui| {
                    for name in peers {
                        let suffix = if name == self.username {
                            "（我）"
                        } else if self.online.contains(&name) {
                            ""
                        } else {
                            "（离线）"
                        };
                        self.conversation(ui, &name, format!("{name}{suffix}"));
                    }
                });
            });
        egui::Panel::bottom("composer")
            .frame(panel(PAPER, 12))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    let id = ui.make_persistent_id("draft");
                    let editor = TextEdit::multiline(&mut self.draft)
                        .id(id)
                        .return_key(egui::KeyboardShortcut::new(
                            egui::Modifiers::SHIFT,
                            egui::Key::Enter,
                        ))
                        .desired_rows(2)
                        .hint_text("输入消息…")
                        .desired_width((ui.available_width() - 76.0).max(80.0));
                    let response = ui.add(editor);
                    let enter = response.has_focus()
                        && ui.input(|i| {
                            i.events.iter().any(|event| {
                                matches!(event, egui::Event::Key { key: egui::Key::Enter,
                            pressed: true, modifiers, .. } if !modifiers.shift)
                            })
                        });
                    if ui
                        .add_sized(
                            [64.0, 32.0],
                            egui::Button::new(RichText::new("发送").color(Color32::WHITE))
                                .fill(TEAL),
                        )
                        .clicked()
                        || enter
                    {
                        self.send_message();
                        response.request_focus();
                    }
                });
                ui.colored_label(
                    MUTED,
                    if self.status.is_empty() {
                        "Enter 发送　Shift+Enter 换行"
                    } else {
                        &self.status
                    },
                );
            });
        egui::CentralPanel::default()
            .frame(panel(Color32::WHITE, 16))
            .show(ui, |ui| {
                ScrollArea::vertical()
                    .id_salt(&self.selected)
                    .stick_to_bottom(true)
                    .show(ui, |ui| {
                        if let Some(entries) = self.history.get(&self.selected) {
                            for entry in entries {
                                match entry {
                                    Entry::Notice(text) => {
                                        ui.label(
                                            RichText::new(format!("[系统] {text}"))
                                                .small()
                                                .color(MUTED),
                                        );
                                    }
                                    Entry::Message { from, text } => {
                                        ui.label(
                                            RichText::new(format!("{from}:")).color(TEAL).strong(),
                                        );
                                        ui.add(egui::Label::new(text).wrap());
                                    }
                                }
                                ui.add_space(6.0);
                            }
                        }
                    });
            });
    }
}

impl eframe::App for Chat {
    fn ui(&mut self, ui: &mut Ui, _: &mut eframe::Frame) {
        self.receive();
        if self.screen == Screen::Chat {
            self.chat_screen(ui);
        } else {
            self.login_screen(ui);
        }
    }
}

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([840.0, 580.0])
            .with_min_inner_size([580.0, 480.0]),
        ..Default::default()
    };
    eframe::run_native(
        "LAN Chat",
        options,
        Box::new(|cc| Ok(Box::new(Chat::new(cc)?))),
    )
}
