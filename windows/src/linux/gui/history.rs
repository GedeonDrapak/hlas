//! "Hlas History": search, read, copy and reformat the last 50 dictations,
//! stored only on this PC. Port of `win/ui/history.rs`. A one-second timer
//! runs while the window is visible and reloads when `state::generation()`
//! changes (a new dictation, Smart text, a cleared history).

use super::{common, style};
use crate::app::coordinator::{self, Work};
use crate::app::state;
use crate::core::config::OutputMode;
use crate::core::history::Entry;
use chrono::TimeZone;
use common::VisibleTimer;
use gtk::{pango, prelude::*};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::Duration;

/// Characters of a dictation shown in its list row.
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
    /// History ids in list order.
    ids: RefCell<Vec<u64>>,
    seen_generation: Cell<u64>,
    clear_armed: Cell<bool>,
    /// Rebuilding the list; row selection signals are ignored meanwhile.
    reloading: Cell<bool>,
    timer: VisibleTimer,
    smart_pending: Cell<bool>,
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

/// Day and time of a dictation in local time, like on Windows.
fn when(unix: i64) -> String {
    chrono::Local
        .timestamp_opt(unix, 0)
        .single()
        .map(|t| t.format("%d.%m. %H:%M").to_string())
        .unwrap_or_default()
}

/// The text on one line with whitespace collapsed, cut to `max` characters.
fn one_line(text: &str, max: usize) -> String {
    let flat = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if flat.chars().count() <= max {
        flat
    } else {
        format!("{}...", flat.chars().take(max).collect::<String>())
    }
}

fn mode_name(mode: OutputMode) -> &'static str {
    if mode == OutputMode::Smart {
        "Smart"
    } else {
        "Text"
    }
}

/// The left part of a row: "date · Smart" or "date · Text".
fn row_meta(date: &str, mode: OutputMode) -> String {
    format!("{date}  ·  {}", mode_name(mode))
}

/// The detail box: the text, and the original transcript under it when it differs.
fn detail_text(entry: &Entry) -> String {
    let mut text = entry.text.clone();
    if entry.original() != entry.text {
        text.push_str("\n\n--- Original transcript ---\n");
        text.push_str(entry.original());
    }
    text
}

fn empty_hint(history_enabled: bool) -> &'static str {
    if history_enabled {
        "Nothing here yet. Press your shortcut and speak."
    } else {
        "History is off. Turn it on in Settings."
    }
}

fn build() -> Rc<HistoryWindow> {
    let window = style::window("Hlas History", 680, 570);
    let root = style::vbox(10);
    style::pad(&root, 20);

    root.append(&style::label("History", "hlas-heading"));
    root.append(&style::dim(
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

    let view = gtk::TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(8)
        .bottom_margin(8)
        .left_margin(8)
        .right_margin(8)
        .build();
    let detail = view.buffer();
    let detail_scroll = gtk::ScrolledWindow::builder()
        .child(&view)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .min_content_height(120)
        .has_frame(true)
        .build();
    root.append(&detail_scroll);

    let buttons = style::hbox(10);
    let copy = style::button("Copy text", "hlas-primary");
    let copy_original = style::button("Copy original", "");
    let smart = style::button("Make smart text", "");
    let spacer = style::hbox(0);
    spacer.set_hexpand(true);
    let clear = style::button("Clear all", "hlas-danger");
    buttons.append(&copy);
    buttons.append(&copy_original);
    buttons.append(&smart);
    buttons.append(&spacer);
    buttons.append(&clear);
    root.append(&buttons);

    let note = style::dim("");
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
        smart_pending: Cell::new(false),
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
    let weak = Rc::downgrade(&ui);
    ui.copy.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.copy_selected(false);
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.copy_original.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.copy_selected(true);
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.smart.connect_clicked(move |_| {
        let Some(ui) = weak.upgrade() else { return };
        if let Some((id, raw)) = ui.selected().map(|e| (e.id, e.original().to_string())) {
            if ui.smart_pending.replace(true) {
                return;
            }
            ui.smart.set_sensitive(false);
            let weak = Rc::downgrade(&ui);
            common::background(
                move || {
                    coordinator::request(Work::Smart {
                        raw,
                        history_id: Some(id),
                    })
                },
                move |result| {
                    let Some(ui) = weak.upgrade() else {
                        return;
                    };
                    ui.smart_pending.set(false);
                    ui.show_selected();
                    let message = match result {
                        Ok(admission) => admission.message().unwrap_or(
                            "Smart text request accepted. The result opens in its own window.",
                        ),
                        Err(message) => message,
                    };
                    ui.note.set_label(message);
                },
            );
        }
    });
    let weak = Rc::downgrade(&ui);
    ui.clear.connect_clicked(move |_| {
        let Some(ui) = weak.upgrade() else { return };
        if ui.clear_armed.get() {
            state::clear_history();
            ui.clear_armed.set(false);
            ui.clear.set_label("Clear all");
            ui.reload();
        } else {
            ui.clear_armed.set(true);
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
                    (
                        e.id,
                        row_meta(&when(e.date), e.mode),
                        one_line(&e.text, ROW_CHARS),
                    )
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
                .set_text(empty_hint(state::config().history_enabled));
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
        self.smart.set_sensitive(!self.smart_pending.get());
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
    let row = style::hbox(14);
    style::pad(&row, 8);
    let meta = style::dim(meta);
    meta.set_wrap(false);
    meta.set_width_chars(16);
    let text = gtk::Label::builder()
        .label(text)
        .xalign(0.0)
        .hexpand(true)
        .ellipsize(pango::EllipsizeMode::End)
        .single_line_mode(true)
        .build();
    row.append(&meta);
    row.append(&text);
    row
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(text: &str, raw: Option<&str>) -> Entry {
        Entry {
            id: 1,
            text: text.into(),
            raw_text: raw.map(Into::into),
            mode: OutputMode::Transcript,
            engine: None,
            duration: None,
            date: 0,
        }
    }

    #[test]
    fn one_line_collapses_whitespace() {
        assert_eq!(one_line("  a\n\nb\tc  ", 140), "a b c");
    }

    #[test]
    fn one_line_cuts_at_140_characters() {
        let long = "ž".repeat(150);
        assert_eq!(
            one_line(&long, ROW_CHARS),
            format!("{}...", "ž".repeat(140))
        );
        assert_eq!(one_line(&"x".repeat(140), ROW_CHARS), "x".repeat(140));
    }

    #[test]
    fn row_meta_names_the_mode() {
        assert_eq!(
            row_meta("01.02. 03:04", OutputMode::Smart),
            "01.02. 03:04  ·  Smart"
        );
        assert_eq!(
            row_meta("01.02. 03:04", OutputMode::Transcript),
            "01.02. 03:04  ·  Text"
        );
    }

    #[test]
    fn when_uses_day_month_and_time() {
        // 14 or 15 November 2023, whatever the local time zone.
        let text = when(1_700_000_000);
        assert_eq!(text.len(), "14.11. 22:13".len());
        assert_eq!(&text[2..6], ".11.");
    }

    #[test]
    fn detail_shows_original_only_when_it_differs() {
        assert_eq!(detail_text(&entry("Hi.", None)), "Hi.");
        assert_eq!(detail_text(&entry("Hi.", Some("Hi."))), "Hi.");
        assert_eq!(
            detail_text(&entry("Hello.", Some("hello"))),
            "Hello.\n\n--- Original transcript ---\nhello"
        );
    }

    #[test]
    fn empty_hint_follows_the_history_switch() {
        assert!(empty_hint(true).starts_with("Nothing here yet"));
        assert_eq!(empty_hint(false), "History is off. Turn it on in Settings.");
        for text in [empty_hint(true), empty_hint(false)] {
            assert!(!text.contains(['\u{2013}', '\u{2014}']));
        }
    }
}
