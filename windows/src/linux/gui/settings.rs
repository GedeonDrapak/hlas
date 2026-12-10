use gtk::prelude::*;
use std::cell::RefCell;

thread_local! {
    static WINDOW: RefCell<Option<gtk::Window>> = const { RefCell::new(None) };
}

pub(super) fn present() {
    WINDOW.with_borrow_mut(|slot| {
        let window = slot.get_or_insert_with(|| {
            let window = gtk::Window::builder()
                .title("Hlas Settings")
                .default_width(780)
                .default_height(540)
                .hide_on_close(true)
                .build();
            window.set_child(Some(&gtk::Label::new(Some("Settings"))));
            window
        });
        window.present();
    });
}
