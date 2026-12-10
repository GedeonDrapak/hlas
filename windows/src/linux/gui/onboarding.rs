use gtk::prelude::*;
use std::cell::RefCell;

thread_local! {
    static WINDOW: RefCell<Option<gtk::Window>> = const { RefCell::new(None) };
}

pub(super) fn present(step: usize) {
    WINDOW.with_borrow_mut(|slot| {
        let window = slot.get_or_insert_with(|| {
            gtk::Window::builder()
                .title("Welcome to Hlas")
                .default_width(760)
                .default_height(500)
                .hide_on_close(true)
                .build()
        });
        window.set_child(Some(&gtk::Label::new(Some(&format!(
            "Welcome - step {step}"
        )))));
        window.present();
    });
}
