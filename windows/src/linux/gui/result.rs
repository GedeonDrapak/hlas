//! "Your text" window: shown when a transcript could not be pasted (paste
//! timed out or was refused, possible background audio, Smart text from
//! history, an audio file). The text is editable and one click copies it.
//! Like on Windows nothing goes back to the coordinator: it has already
//! saved the result to history and as the last result.

use super::style;
use gtk::prelude::*;
use std::cell::RefCell;

struct ResultWindow {
    window: gtk::Window,
    message: gtk::Label,
    buffer: gtk::TextBuffer,
    original_row: gtk::Box,
    show_original: gtk::Switch,
    copy: gtk::Button,
    /// (text, original) of the result on show.
    content: RefCell<(String, String)>,
}

thread_local! {
    static WINDOW: RefCell<Option<std::rc::Rc<ResultWindow>>> = const { RefCell::new(None) };
}

pub(super) fn present(text: &str, original: &str, message: &str) {
    let ui = WINDOW.with(|cell| cell.borrow_mut().get_or_insert_with(build).clone());
    *ui.content.borrow_mut() = (text.to_string(), original.to_string());
    ui.message.set_label(message);
    ui.message.set_visible(!message.is_empty());
    ui.show_original.set_active(false);
    ui.buffer.set_text(text);
    ui.original_row
        .set_visible(!original.is_empty() && original != text);
    ui.copy.set_label("Copy text");
    ui.window.present();
    ui.copy.grab_focus();
}

fn build() -> std::rc::Rc<ResultWindow> {
    let window = style::window("Your text", 580, 420);
    let root = style::vbox(12);
    style::pad(&root, 24);

    root.append(&style::label("Your text", "hlas-heading"));
    let message = style::dim("");
    root.append(&message);

    let view = gtk::TextView::builder()
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(8)
        .bottom_margin(8)
        .left_margin(8)
        .right_margin(8)
        .build();
    let buffer = view.buffer();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&view)
        .vexpand(true)
        .has_frame(true)
        .build();
    root.append(&scroll);

    let footer = style::hbox(12);
    let show_original = gtk::Switch::new();
    let original_row = style::hbox(10);
    original_row.append(&show_original);
    original_row.append(&style::label("Show original transcript", ""));
    original_row.set_hexpand(true);
    footer.append(&original_row);
    let spacer = style::hbox(0);
    spacer.set_hexpand(true);
    footer.append(&spacer);
    let close = style::button("Close", "flat");
    let copy = style::button("Copy text", "hlas-primary");
    footer.append(&close);
    footer.append(&copy);
    root.append(&footer);
    window.set_child(Some(&root));

    let ui = std::rc::Rc::new(ResultWindow {
        window,
        message,
        buffer,
        original_row,
        show_original,
        copy,
        content: RefCell::new((String::new(), String::new())),
    });

    let weak = std::rc::Rc::downgrade(&ui);
    close.connect_clicked(move |_| {
        if let Some(ui) = weak.upgrade() {
            ui.window.set_visible(false);
        }
    });
    let weak = std::rc::Rc::downgrade(&ui);
    ui.copy.connect_clicked(move |button| {
        if let Some(ui) = weak.upgrade() {
            style::copy(button, &style::buffer_text(&ui.buffer));
            style::flash(button, "Copied", "Copy text");
        }
    });
    let weak = std::rc::Rc::downgrade(&ui);
    ui.show_original.connect_state_set(move |_, on| {
        if let Some(ui) = weak.upgrade() {
            let (text, original) = ui.content.borrow().clone();
            ui.buffer.set_text(if on { &original } else { &text });
            ui.copy.set_label("Copy text");
        }
        gtk::glib::Propagation::Proceed
    });
    ui
}
