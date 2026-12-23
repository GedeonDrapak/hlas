use gtk::prelude::*;
const CSS: &str = "
button.hlas-primary { background: #00E67E; color: #0F0F0F; font-weight: bold; }
button.hlas-primary:hover { background: #2BF295; }
button.hlas-primary:active { background: #00C46B; }
button.hlas-primary:disabled { background: alpha(#00E67E, 0.4); color: alpha(#0F0F0F, 0.6); }
.hlas-validation { font-weight: bold; border-left: 3px solid #E05252; padding-left: 8px; }
button.hlas-danger { color: #E05252; }
.hlas-sidebar row:selected, button.toggle:checked { box-shadow: inset 3px 0 #00C46B; background: alpha(#00C46B, 0.13); color: @theme_fg_color; }
switch:checked { background: #00E67E; }
progressbar > trough > progress { background: #00E67E; }
.hlas-title { font-size: 20pt; font-weight: bold; }
.hlas-heading { font-size: 15pt; font-weight: bold; }
.hlas-section { font-size: 9pt; font-weight: bold; letter-spacing: 1px; }
.hlas-card { border: 1px solid alpha(currentColor, 0.15); border-radius: 12px; padding: 14px 18px; }
.hlas-sidebar { background: alpha(currentColor, 0.04); }
.hlas-ok { color: #1F9D5A; }
";
pub(super) fn load() {
    let Some(display) = gtk::gdk::Display::default() else {
        return;
    };
    let provider = gtk::CssProvider::new();
    provider.load_from_data(CSS);
    gtk::style_context_add_provider_for_display(
        &display,
        &provider,
        gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
    );
}
pub(super) fn window(title: &str, width: i32, height: i32) -> gtk::Window {
    gtk::Window::builder()
        .title(title)
        .default_width(width)
        .default_height(height)
        .hide_on_close(true)
        .build()
}
pub(super) fn label(text: &str, class: &str) -> gtk::Label {
    let label = gtk::Label::builder()
        .label(text)
        .xalign(0.0)
        .wrap(true)
        .build();
    if !class.is_empty() {
        label.add_css_class(class);
    }
    label
}
pub(super) fn dim(text: &str) -> gtk::Label {
    label(text, "dim-label")
}
pub(super) fn button(text: &str, class: &str) -> gtk::Button {
    let button = gtk::Button::with_label(text);
    if !class.is_empty() {
        button.add_css_class(class);
    }
    button
}
pub(super) fn vbox(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Vertical, spacing)
}
pub(super) fn hbox(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Horizontal, spacing)
}
pub(super) fn card() -> gtk::Box {
    let card = vbox(10);
    card.add_css_class("hlas-card");
    card
}
pub(super) fn column(spacing: i32, children: &[&dyn AsRef<gtk::Widget>]) -> gtk::Box {
    pack(vbox(spacing), children)
}
pub(super) fn line(spacing: i32, children: &[&dyn AsRef<gtk::Widget>]) -> gtk::Box {
    pack(hbox(spacing), children)
}
pub(super) fn section(children: &[&dyn AsRef<gtk::Widget>]) -> gtk::Box {
    pack(card(), children)
}
fn pack(parent: gtk::Box, children: &[&dyn AsRef<gtk::Widget>]) -> gtk::Box {
    for child in children {
        parent.append(child.as_ref());
    }
    parent
}
pub(super) fn row(title: &str, hint: &str, control: &impl IsA<gtk::Widget>) -> gtk::Box {
    let text = column(2, &[&label(title, "")]);
    text.set_hexpand(true);
    if !hint.is_empty() {
        text.append(&dim(hint));
    }
    control.set_valign(gtk::Align::Center);
    line(18, &[&text, control])
}
pub(super) fn pad(widget: &impl IsA<gtk::Widget>, margin: i32) {
    widget.set_margin_top(margin);
    widget.set_margin_bottom(margin);
    widget.set_margin_start(margin);
    widget.set_margin_end(margin);
}
pub(super) fn buffer_text(buffer: &gtk::TextBuffer) -> String {
    let (start, end) = buffer.bounds();
    buffer.text(&start, &end, false).to_string()
}
/// Put text on the clipboard through GTK, which works on Wayland while one
/// of our windows has focus (a click on a button gives it that).
pub(super) fn copy(widget: &impl IsA<gtk::Widget>, text: &str) {
    widget.clipboard().set_text(text);
}
pub(super) fn flash(button: &gtk::Button, text: &str, rest: &str) {
    button.set_label(text);
    let button = button.downgrade();
    let rest = rest.to_string();
    gtk::glib::timeout_add_local_once(std::time::Duration::from_secs(2), move || {
        if let Some(button) = button.upgrade() {
            button.set_label(&rest);
        }
    });
}
/// The command a keyboard shortcut should run: the AppImage file when we
/// run from one, else this binary (`/usr/bin/hlas` from the .deb). Fall back
/// to `hlas` on PATH if neither path passes the autostart trust checks.
pub(super) fn toggle_command() -> String {
    let exe = crate::linux::autostart::executable().unwrap_or_else(|_| "hlas".into());
    toggle_command_for(&exe)
}
fn toggle_command_for(exe: &std::path::Path) -> String {
    format!("{} --toggle", gtk::glib::shell_quote(exe).to_string_lossy())
}
pub(super) fn keyboard_settings() -> Option<(&'static str, &'static [&'static str])> {
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    if desktop.contains("GNOME") && std::path::Path::new("/usr/bin/gnome-control-center").is_file()
    {
        Some(("/usr/bin/gnome-control-center", &["keyboard"]))
    } else if desktop.contains("KDE") && std::path::Path::new("/usr/bin/systemsettings").is_file() {
        Some(("/usr/bin/systemsettings", &["kcm_keys"]))
    } else {
        None
    }
}
pub(super) fn open_keyboard_settings() {
    if let Some((program, args)) = keyboard_settings() {
        if let Err(e) = std::process::Command::new(program).args(args).spawn() {
            log::warn!("could not open keyboard settings: {e}");
        }
    }
}
pub(super) fn bold(text: &str) -> gtk::Label {
    let label = label("", "");
    label.set_markup(&format!("<b>{}</b>", gtk::glib::markup_escape_text(text)));
    label
}
pub(super) fn separator() -> gtk::Separator {
    gtk::Separator::new(gtk::Orientation::Horizontal)
}
pub(super) fn segmented(names: &[&str]) -> (gtk::Box, Vec<gtk::ToggleButton>) {
    let group = hbox(0);
    group.add_css_class("linked");
    // Six equal parts would be as wide as six times the longest name.
    group.set_homogeneous(names.len() < 6);
    let mut buttons: Vec<gtk::ToggleButton> = Vec::new();
    for name in names {
        let button = gtk::ToggleButton::with_label(name);
        button.set_hexpand(true);
        if let Some(first) = buttons.first() {
            button.set_group(Some(first));
        }
        group.append(&button);
        buttons.push(button);
    }
    (group, buttons)
}
pub(super) fn text_area(height: i32, edit: bool) -> (gtk::ScrolledWindow, gtk::TextView) {
    let view = gtk::TextView::builder()
        .editable(edit)
        .cursor_visible(edit)
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(8)
        .bottom_margin(8)
        .left_margin(8)
        .right_margin(8)
        .build();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&view)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .has_frame(true)
        .min_content_height(height)
        .build();
    (scroll, view)
}
pub(super) struct Shortcut {
    pub widget: gtk::Box,
    hint: gtk::Label,
    command: gtk::Label,
    keyboard: gtk::Button,
    create: gtk::Button,
}
impl Shortcut {
    pub fn new(title: &str, hint: &str) -> Self {
        let hint = dim(hint);
        let command = label("", "monospace");
        command.set_selectable(true);
        command.set_wrap_mode(gtk::pango::WrapMode::Char);
        let copy_command = button("Copy command", "");
        let keyboard = button("Open keyboard settings", "");
        let create = button(
            &format!("Create shortcut {}", crate::linux::gnome_shortcut::LABEL),
            "suggested-action",
        );
        let buttons = line(10, &[&create, &copy_command, &keyboard]);
        let widget = section(&[&bold(title), &hint, &command, &buttons]);
        copy_command.connect_clicked(|button| {
            copy(button, &toggle_command());
            flash(button, "Copied", "Copy command");
        });
        keyboard.connect_clicked(|_| open_keyboard_settings());
        let hint_label = hint.clone();
        create.connect_clicked(move |button| {
            match crate::linux::gnome_shortcut::create(&toggle_command()) {
                Ok(()) => {
                    hint_label.set_label(&format!(
                        "Done. Press {} to start and stop dictation. You can change it in your keyboard settings.",
                        crate::linux::gnome_shortcut::LABEL
                    ));
                    button.set_sensitive(false);
                }
                Err(e) => {
                    log::warn!("GNOME shortcut: {e}");
                    hint_label.set_label("Could not create the shortcut. Add it in your keyboard settings with this command:");
                }
            }
        });
        Self {
            widget,
            hint,
            command,
            keyboard,
            create,
        }
    }
    pub fn refresh(&self) {
        self.command.set_label(&toggle_command());
        self.keyboard.set_visible(keyboard_settings().is_some());
        self.create
            .set_visible(crate::linux::gnome_shortcut::available());
    }
    pub fn set_hint(&self, hint: &str) {
        self.hint.set_label(hint);
    }
}
pub(super) fn launch_control() -> (gtk::Box, gtk::Switch, gtk::Label) {
    let switch = gtk::Switch::new();
    let error = label("", "error");
    error.set_visible(false);
    let card = section(&[
        &row(
            "Start Hlas when I sign in",
            "Keep dictation ready in the tray.",
            &switch,
        ),
        &error,
    ]);
    (card, switch, error)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn shortcut_quotes_the_entire_path() {
        for path in [
            "/usr/bin/hlas",
            "/tmp/Hlas(test).AppImage",
            "/tmp/a b's.AppImage",
            "/tmp/$HOME;`id`\\x\n.AppImage",
            "/tmp/Hlás.AppImage",
        ] {
            let command = toggle_command_for(std::path::Path::new(path));
            let quoted = command.strip_suffix(" --toggle").unwrap();
            let unquoted = gtk::glib::shell_unquote(quoted).unwrap();
            assert_eq!(unquoted.as_os_str(), std::ffi::OsStr::new(path));
        }
    }
}
