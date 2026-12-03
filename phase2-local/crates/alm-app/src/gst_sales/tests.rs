use std::collections::HashMap;
use std::sync::Mutex;

use alm_core::{Role, permissions::Capability};

use crate::ipc::State;
use crate::session_policy::{Access, classify};
use crate::{Trial, billing_tests::day, screen_tests::Root};

#[test]
fn gst_live_is_registered_and_refreshes_the_rendered_lines_and_totals_without_saving() {
    let registration = include_str!("../lib.rs")
        .split_once("= tauri::generate_handler![")
        .unwrap()
        .1
        .split_once("];")
        .unwrap()
        .0;
    assert!(
        registration
            .split(',')
            .any(|handler| handler.trim() == "gst_sales::gst_live"),
        "gst_live is missing from the Tauri handler list"
    );
    assert_eq!(
        classify("gst_live"),
        Some(Access::Gate(Capability::GstSales))
    );

    let root = Root::new("gst-live");
    let mut trial = Trial::open(&root.0, Some(day())).unwrap();
    trial.gst_new_form().unwrap();
    let html = trial.render("gstsales").unwrap();
    let editor = html
        .split("<form ")
        .skip(1)
        .filter_map(|part| part.split_once('>').map(|(tag, _)| tag))
        .find(|tag| tag.contains(r#"data-action="gst_submit""#))
        .expect("GST editor form");
    assert!(editor.contains(r#"data-live="gst_live""#));
    assert!(editor.contains(r#"data-target="gst-lines""#));
    assert!(editor.contains(r#"data-payload="terms""#));
    assert!(html.contains(r#"<div id="gst-lines">"#));
    let form_before = trial.gst_form.clone();
    let ledger_before = trial.authority.gst_bill_ledger(Role::Owner).unwrap();
    let state = Mutex::new(trial);
    let terms = HashMap::from([
        ("item_0".into(), "Synthetic Soda".into()),
        ("qty_0".into(), "2".into()),
        ("rate_0".into(), "118".into()),
        ("gst_0".into(), "18".into()),
        ("_changed".into(), "qty_0".into()),
    ]);

    let fragment = super::gst_live(State::for_test(&state, "gst_live").unwrap(), terms).unwrap();

    assert!(fragment.starts_with(r#"<div id="gst-lines">"#));
    assert!(fragment.contains(r#"<span class="num" id="gst-amount-0">₹236.00</span>"#));
    assert!(fragment.contains(r#"<span class="muted">Total</span><b>₹236.00</b>"#));
    for (id, value) in [
        ("gst-qty-0", "2"),
        ("gst-rate-0", "118"),
        ("gst-gst-0", "18"),
    ] {
        let input = fragment
            .split("<input ")
            .find(|tag| tag.contains(&format!(r#"id="{id}""#)))
            .unwrap_or_else(|| panic!("{id} keeps its id for the caret"));
        assert!(input.contains(&format!(r#"value="{value}""#)), "{id}");
    }
    assert!(!fragment.contains("<form"));
    let trial = state.lock().unwrap();
    assert_eq!(trial.gst_form, form_before);
    assert_eq!(
        trial.authority.gst_bill_ledger(Role::Owner).unwrap(),
        ledger_before
    );
}
