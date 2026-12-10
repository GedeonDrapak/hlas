//! Look of the Linux windows: the desktop's own GTK theme (light or dark,
//! its font) with the Hlas green as the accent, plus small builders the
//! windows share so they line up with each other.

use gtk::prelude::*;

/// Hlas green from the Windows skin (`ds::BRAND`), with dark text on it.
const CSS: &str = "
button.hlas-primary { background: #00E67E; color: #0F0F0F; font-weight: bold; }
button.hlas-primary:hover { background: #2BF295; }
button.hlas-primary:active { background: #00C46B; }
button.hlas-primary:disabled { background: alpha(#00E67E, 0.4); color: alpha(#0F0F0F, 0.6); }
button.hlas-danger { color: #E05252; }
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

/// A window that hides on close, so it keeps its state and opens fast.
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

/// Secondary text under a title, in the theme's dim colour.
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

/// A rounded card holding related rows.
pub(super) fn card() -> gtk::Box {
    let card = vbox(10);
    card.add_css_class("hlas-card");
    card
}

/// A settings row: title and optional hint on the left, the control on the right.
pub(super) fn row(title: &str, hint: &str, control: &impl IsA<gtk::Widget>) -> gtk::Box {
    let text = vbox(2);
    text.set_hexpand(true);
    text.append(&label(title, ""));
    if !hint.is_empty() {
        text.append(&dim(hint));
    }
    let row = hbox(18);
    row.append(&text);
    control.set_valign(gtk::Align::Center);
    row.append(control);
    row
}

/// Margins on all sides, for a window's top-level box.
pub(super) fn pad(widget: &impl IsA<gtk::Widget>, margin: i32) {
    widget.set_margin_top(margin);
    widget.set_margin_bottom(margin);
    widget.set_margin_start(margin);
    widget.set_margin_end(margin);
}

/// The whole text of a buffer.
pub(super) fn buffer_text(buffer: &gtk::TextBuffer) -> String {
    let (start, end) = buffer.bounds();
    buffer.text(&start, &end, false).to_string()
}

/// Put text on the clipboard through GTK, which works on Wayland while one
/// of our windows has focus (a click on a button gives it that).
pub(super) fn copy(widget: &impl IsA<gtk::Widget>, text: &str) {
    widget.clipboard().set_text(text);
}

/// Show `text` on the button for two seconds, then `rest` again.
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
/// run from one, else this binary (`/usr/bin/hlas` from the .deb).
pub(super) fn toggle_command() -> String {
    let exe = std::env::var_os("APPIMAGE")
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::current_exe().ok())
        .unwrap_or_else(|| "hlas".into());
    toggle_command_for(&exe)
}

fn toggle_command_for(exe: &std::path::Path) -> String {
    format!("{} --toggle", gtk::glib::shell_quote(exe).to_string_lossy())
}

/// The desktop's keyboard shortcut settings, when we know how to open them.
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
            assert_eq!(
                gtk::glib::shell_unquote(quoted).unwrap().as_os_str(),
                std::ffi::OsStr::new(path)
            );
        }
    }
}
