use super::common;
use super::style::{self, *};
use gtk::prelude::*;
use std::{cell::RefCell, rc::Rc};
struct ResultWindow {
    window: gtk::Window,
    message: gtk::Label,
    buffer: gtk::TextBuffer,
    original_row: gtk::Box,
    show_original: gtk::Switch,
    copy: gtk::Button,
    content: RefCell<(String, String)>,
}
thread_local! {
    static WINDOW: RefCell<Option<Rc<ResultWindow>>> = const { RefCell::new(None) };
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
fn build() -> Rc<ResultWindow> {
    let window = window("Your text", 580, 420);
    let root = vbox(12);
    pad(&root, 24);
    root.append(&label("Your text", "hlas-heading"));
    let message = dim("");
    root.append(&message);
    let (scroll, view) = text_area(0, true);
    scroll.set_vexpand(true);
    let buffer = view.buffer();
    root.append(&scroll);
    let show_original = gtk::Switch::new();
    let original_row = line(
        10,
        &[&show_original, &label("Show original transcript", "")],
    );
    original_row.set_hexpand(true);
    let spacer = hbox(0);
    spacer.set_hexpand(true);
    let close = button("Close", "flat");
    let copy = button("Copy text", "hlas-primary");
    let footer = line(12, &[&original_row, &spacer, &close, &copy]);
    root.append(&footer);
    window.set_child(Some(&root));
    let ui = Rc::new(ResultWindow {
        window,
        message,
        buffer,
        original_row,
        show_original,
        copy,
        content: RefCell::new((String::new(), String::new())),
    });
    common::on_click(&ui, &close, |ui| ui.window.set_visible(false));
    common::on_click(&ui, &ui.copy, |ui| {
        style::copy(&ui.copy, &buffer_text(&ui.buffer));
        style::flash(&ui.copy, "Copied", "Copy text");
    });
    let weak = Rc::downgrade(&ui);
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
