use super::common::{self, *};
use super::style::{self, *};
use crate::app::coordinator::Event;
use crate::app::state;
use crate::core::config::OutputMode;
use crate::core::history::Entry;
use chrono::TimeZone;
use gtk::{pango, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::Duration;
const ROW_CHARS: usize = 140;
struct HistoryWindow {
    window: gtk::Window,
    search: gtk::SearchEntry,
    list: gtk::ListBox,
    detail: gtk::TextBuffer,
    copy: gtk::Button,
    copy_original: gtk::Button,
    smart: gtk::Button,
    clear: gtk::Button,
    note: gtk::Label,
    ids: RefCell<Vec<u64>>,
    seen_generation: Cell<u64>,
    clear_armed: Cell<bool>,
    /// Rebuilding the list; row selection signals are ignored meanwhile.
    reloading: Cell<bool>,
    timer: VisibleTimer,
}
thread_local! {
    static WINDOW: RefCell<Option<Rc<HistoryWindow>>> = const { RefCell::new(None) };
}
pub(super) fn present() {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    ui.clear_armed.set(false);
    ui.clear.set_label("Clear all");
    ui.note.set_label("");
    ui.reload();
    ui.window.present();
    ui.search.grab_focus();
    VisibleTimer::start(
        &ui,
        Duration::from_secs(1),
        |ui| (&ui.window, &ui.timer),
        |ui| {
            if state::generation() != ui.seen_generation.get() {
                ui.reload();
            }
        },
    );
}
fn when(unix: i64) -> String {
    chrono::Local
        .timestamp_opt(unix, 0)
        .single()
        .map(|t| t.format("%d.%m. %H:%M").to_string())
        .unwrap_or_default()
}
fn one_line(text: &str, max: usize) -> String {
    let flat = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if flat.chars().count() <= max {
        flat
    } else {
        format!("{}...", flat.chars().take(max).collect::<String>())
    }
}
fn row_meta(date: &str, mode: OutputMode) -> String {
    let name = ["Text", "Smart"][usize::from(mode == OutputMode::Smart)];
    format!("{date}  ·  {name}")
}
fn detail_text(entry: &Entry) -> String {
    let mut text = entry.text.clone();
    if entry.original() != entry.text {
        text.push_str("\n\n--- Original transcript ---\n");
        text.push_str(entry.original());
    }
    text
}
const EMPTY_HINTS: [&str; 2] = [
    "History is off. Turn it on in Settings.",
    "Nothing here yet. Press your shortcut and speak.",
];
fn build() -> Rc<HistoryWindow> {
    let window = window("Hlas History", 680, 570);
    let root = vbox(10);
    pad(&root, 20);
    root.append(&label("History", "hlas-heading"));
    root.append(&dim(
        "Stored only on this PC. Search covers the text and the original transcript.",
    ));
    let search = gtk::SearchEntry::new();
    root.append(&search);
    let list = gtk::ListBox::new();
    list.set_selection_mode(gtk::SelectionMode::Single);
    let list_scroll = gtk::ScrolledWindow::builder()
        .child(&list)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .min_content_height(200)
        .has_frame(true)
        .build();
    root.append(&list_scroll);
    let (detail_scroll, view) = text_area(120, false);
    let detail = view.buffer();
    root.append(&detail_scroll);
    let copy = button("Copy text", "hlas-primary");
    let copy_original = button("Copy original", "");
    let smart = button("Make smart text", "");
    let spacer = hbox(0);
    spacer.set_hexpand(true);
    let clear = button("Clear all", "hlas-danger");
    let notes = button("Meeting Notes", "");
    let delete = button("Delete", "hlas-danger");
    let entry_spacer = hbox(0);
    entry_spacer.set_hexpand(true);
    root.append(&line(10, &[&notes, &entry_spacer, &delete]));
    let buttons = line(10, &[&copy, &copy_original, &smart, &spacer, &clear]);
    root.append(&buttons);
    let note = dim("");
    root.append(&note);
    window.set_child(Some(&root));
    let ui = Rc::new(HistoryWindow {
        window,
        search,
        list,
        detail,
        copy,
        copy_original,
        smart,
        clear,
        note,
        ids: RefCell::new(Vec::new()),
        seen_generation: Cell::new(0),
        clear_armed: Cell::new(false),
        reloading: Cell::new(false),
        timer: VisibleTimer::default(),
    });
    let weak = Rc::downgrade(&ui);
    ui.search.connect_search_changed(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.reload();
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.list.connect_row_selected(move |_, _| {
        if let Some(ui) = weak.upgrade() {
            if !ui.reloading.get() {
                ui.show_selected();
            }
        }
    });
    common::on_click(&ui, &notes, |ui| {
        if let Some(entry) = ui.selected() {
            super::result::show_notes(entry.original());
        }
    });
    common::on_click(&ui, &delete, |ui| {
        if let Some(id) = ui.selected().map(|e| e.id) {
            state::delete_history(id);
            ui.reload();
            ui.note.set_label("Deleted.");
        }
    });
    common::on_click(&ui, &ui.copy, |ui| ui.copy_selected(false));
    common::on_click(&ui, &ui.copy_original, |ui| ui.copy_selected(true));
    common::on_click(&ui, &ui.smart, |ui| {
        if let Some((id, raw)) = ui.selected().map(|e| (e.id, e.original().to_string())) {
            let message = common::submit(Event::MakeSmart {
                raw,
                history_id: Some(id),
            })
            .err()
            .unwrap_or("Smart text request sent. The result opens in its own window.");
            ui.note.set_label(message);
        }
    });
    common::on_click(&ui, &ui.clear, |ui| {
        if ui.clear_armed.replace(!ui.clear_armed.get()) {
            state::clear_history();
            ui.clear.set_label("Clear all");
            ui.reload();
        } else {
            ui.clear.set_label("Click to confirm");
        }
    });
    ui
}
impl HistoryWindow {
    fn selected(&self) -> Option<Entry> {
        let index = usize::try_from(self.list.selected_row()?.index()).ok()?;
        let id = *self.ids.borrow().get(index)?;
        state::with_history(|h| h.get(id).cloned())
    }
    fn reload(&self) {
        self.seen_generation.set(state::generation());
        let previous = self.selected().map(|e| e.id);
        let query = self.search.text().to_string();
        let rows: Vec<(u64, String, String)> = state::with_history(|h| {
            h.search(&query)
                .into_iter()
                .map(|e| {
                    let meta = row_meta(&when(e.date), e.mode);
                    (e.id, meta, one_line(&e.text, ROW_CHARS))
                })
                .collect()
        });
        self.reloading.set(true);
        while let Some(child) = self.list.first_child() {
            self.list.remove(&child);
        }
        *self.ids.borrow_mut() = rows.iter().map(|(id, _, _)| *id).collect();
        for (_, meta, text) in &rows {
            self.list.append(&row_widget(meta, text));
        }
        let index = previous
            .and_then(|p| self.ids.borrow().iter().position(|id| *id == p))
            .or(if rows.is_empty() { None } else { Some(0) });
        let row = index.and_then(|i| self.list.row_at_index(i32::try_from(i).ok()?));
        self.list.select_row(row.as_ref());
        self.reloading.set(false);
        if rows.is_empty() {
            self.detail
                .set_text(EMPTY_HINTS[usize::from(state::config().history_enabled)]);
        }
        self.show_selected();
    }
    fn show_selected(&self) {
        let Some(entry) = self.selected() else {
            self.copy.set_sensitive(false);
            self.copy_original.set_sensitive(false);
            self.smart.set_sensitive(false);
            return;
        };
        self.detail.set_text(&detail_text(&entry));
        self.copy.set_sensitive(true);
        self.copy_original
            .set_sensitive(entry.original() != entry.text);
        self.smart.set_sensitive(true);
    }
    fn copy_selected(&self, original: bool) {
        if let Some(entry) = self.selected() {
            let text = if original {
                entry.original()
            } else {
                &entry.text
            };
            style::copy(&self.window, text);
            self.note.set_label("Copied.");
        }
    }
}
fn row_widget(meta: &str, text: &str) -> gtk::Box {
    let meta = dim(meta);
    meta.set_wrap(false);
    meta.set_width_chars(16);
    let text = gtk::Label::builder()
        .label(text)
        .xalign(0.0)
        .hexpand(true)
        .ellipsize(pango::EllipsizeMode::End)
        .single_line_mode(true)
        .build();
    let row = line(14, &[&meta, &text]);
    pad(&row, 8);
    row
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn history_text() {
        for (text, max, expected) in [
            ("  a\n\nb\tc  ".into(), 140, "a b c".into()),
            (
                "ž".repeat(150),
                ROW_CHARS,
                format!("{}...", "ž".repeat(140)),
            ),
            ("x".repeat(140), ROW_CHARS, "x".repeat(140)),
        ] {
            assert_eq!(one_line(&text, max), expected);
        }
        for (mode, name) in [
            (OutputMode::Smart, "Smart"),
            (OutputMode::Transcript, "Text"),
        ] {
            assert_eq!(
                row_meta("01.02. 03:04", mode),
                format!("01.02. 03:04  ·  {name}")
            );
        }
        for (text, raw, expected) in [
            ("Hi.", None, "Hi."),
            ("Hi.", Some("Hi."), "Hi."),
            (
                "Hello.",
                Some("hello"),
                "Hello.\n\n--- Original transcript ---\nhello",
            ),
        ] {
            let entry = Entry {
                id: 1,
                text: text.into(),
                raw_text: raw.map(Into::into),
                mode: OutputMode::Transcript,
                engine: None,
                duration: None,
                date: 0,
            };
            assert_eq!(detail_text(&entry), expected);
        }
        let text = when(1_700_000_000);
        assert_eq!(text.len(), "14.11. 22:13".len());
        assert_eq!(&text[2..6], ".11.");
        assert!(EMPTY_HINTS[1].starts_with("Nothing here yet"));
        assert_eq!(EMPTY_HINTS[0], "History is off. Turn it on in Settings.");
    }
}
