//! The draft ID table in `supabase/tests/database/draft_identity.test.sql` is what
//! `DraftId::parse` reads: the pgTAP suite checks the authority's `post_sale` and `sell_crate`
//! against the same rows, so the device and the authority cannot accept different IDs.
#![forbid(unsafe_code)]

use alm_core::DraftId;

fn sql_table() -> Vec<(String, bool)> {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../supabase/tests/database/draft_identity.test.sql");
    let text = std::fs::read_to_string(&path).unwrap();
    let rows = text
        .split_once("-- draft ids: begin")
        .and_then(|(_, rest)| rest.split_once("-- draft ids: end"))
        .map(|(rows, _)| rows)
        .expect("the draft ID table markers");
    rows.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(|line| {
            let (id, accepted) = line
                .trim_end_matches(',')
                .strip_prefix("('")
                .and_then(|row| row.strip_suffix(')'))
                .and_then(|row| row.rsplit_once("', "))
                .unwrap_or_else(|| panic!("malformed row: {line}"));
            let accepted = match accepted {
                "true" => true,
                "false" => false,
                other => panic!("malformed flag {other}: {line}"),
            };
            (id.to_owned(), accepted)
        })
        .collect()
}

#[test]
fn draft_id_table() {
    let rows = sql_table();
    assert!(
        rows.iter().filter(|(_, accepted)| *accepted).count() >= 5,
        "{rows:?}"
    );
    assert!(
        rows.iter().filter(|(_, accepted)| !*accepted).count() >= 5,
        "{rows:?}"
    );
    for (id, accepted) in &rows {
        let parsed = DraftId::parse(id);
        assert_eq!(parsed.is_ok(), *accepted, "DraftId::parse({id:?})");
        assert_eq!(
            DraftId::from_json(&serde_json::Value::from(id.as_str())).is_some(),
            *accepted,
            "DraftId::from_json({id:?})"
        );
        if let Ok(draft) = parsed {
            assert_eq!(
                &draft.to_string(),
                id,
                "an accepted ID is written back unchanged"
            );
        }
    }
}
