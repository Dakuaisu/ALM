use super::*;
use alm_core::confirmation::pending;

#[test]
fn a_second_crate_row_sits_beside_the_first_until_replaced_or_removed() {
    let mut draft = ProvisionalDraft::new(ID, vec![]);
    let replacement = CrateRow::new(qty(1), vec![components()[1]]);
    assert_eq!(draft.replace_crate_row(0, replacement.clone()), None);
    assert!(draft.crate_rows().is_empty());

    let original = CrateRow::new(qty(2), components().to_vec());
    draft.add_crate_row(original.clone());
    draft.add_crate_row(replacement.clone());
    assert_eq!(draft.crate_rows(), [original.clone(), replacement.clone()]);

    assert_eq!(
        draft.replace_crate_row(0, replacement.clone()),
        Some(original)
    );
    assert_eq!(draft.remove_crate_row(1), Some(replacement.clone()));
    assert_eq!(draft.crate_rows(), [replacement]);
}

#[test]
fn crate_requires_exact_current_authority_approval() {
    let draft = distinct_order();
    let mut configured = authority(false, draft.clone());
    for review in [
        configured.review(Role::Owner, ID).unwrap(),
        configured
            .review_named(Role::Owner, ID, money(100))
            .unwrap(),
        configured
            .reconnect_review(Role::Owner, draft.clone())
            .unwrap(),
    ] {
        let amounts = review.amounts().unwrap();
        assert_eq!(
            (
                amounts.exact_packets.numerator(),
                amounts.exact_packets.denominator()
            ),
            (7, 1)
        );
        assert_eq!(
            (amounts.subtotal, amounts.loading, amounts.total),
            (money(900), money(0), money(900))
        );
    }
    assert_eq!(
        configured.review_checkout(Role::Manager, ID, &[], money(100)),
        Err(ConfirmationError::AccessDenied)
    );
    let approved = approval(&mut configured);
    let encoded = pending::encode(&approved);
    let old = "5|43|1|5|2,63726174652D6275796572,53796E746865746963|2;2,9,0;1,2,1|450|13|6,1|100";
    let undated = pending::decode(old).unwrap();
    assert_eq!(undated.draft().bill_date(), None);
    assert_eq!(pending::encode(&undated), old);
    let frozen = old.replace("6,1|", "6,6|");
    assert_eq!(encoded, format!("6|2024-02-29|{frozen}"));
    let decoded = pending::decode(&encoded).unwrap();
    assert_eq!(decoded, approved);
    let mut unapproved = authority(false, draft);
    assert_eq!(
        unapproved.confirm(Role::Owner, REQUEST, &decoded),
        Err(ConfirmationError::StaleReview)
    );
    let altered = pending::decode(&encoded.replace("|100", "|101")).unwrap();
    assert_ne!(altered, approved);
    assert_eq!(
        configured.confirm(Role::Owner, REQUEST, &altered),
        Err(ConfirmationError::StaleReview)
    );
    let altered_product = pending::decode(&encoded.replace(";1,2,1", ";2,2,1")).unwrap();
    assert_ne!(altered_product, approved);
    assert_eq!(
        configured.confirm(Role::Owner, REQUEST, &altered_product),
        Err(ConfirmationError::StaleReview)
    );
    assert!(pending::decode(&encoded.replace("6,6|", "6,0|")).is_err());
    let fractional = pending::decode(&encoded.replace(";2,9,0", ";2,8,0")).unwrap();
    let amounts = fractional.amounts().unwrap();
    assert_eq!(
        (
            amounts.exact_packets.numerator(),
            amounts.exact_packets.denominator()
        ),
        (20, 3)
    );
    assert_eq!(
        (amounts.subtotal, amounts.loading, amounts.total),
        (money(900), money(87), money(987))
    );
    assert_eq!(
        configured.confirm(Role::Owner, REQUEST, &fractional),
        Err(ConfirmationError::StaleReview)
    );
    configured.set_crate_rate(money(451)).unwrap();
    assert_eq!(
        configured.confirm(Role::Owner, REQUEST, &approved),
        Err(ConfirmationError::StaleReview)
    );
    assert_eq!(effects(&configured), (0, 0, 0, 1, 0, 0));
    assert_eq!(effects(&unapproved), (0, 0, 0, 1, 0, 0));
}

#[test]
fn mixed_empty_and_overflowing_crate_inputs_are_declined() {
    for (draft, error) in [
        (
            order(
                CrateRow::new(qty(2), components().to_vec()),
                vec![DraftLine::new(CASE, qty(1))],
            ),
            ConfirmationError::InvalidDraft,
        ),
        (
            order(CrateRow::new(qty(2), vec![]), vec![]),
            ConfirmationError::MissingBillableItems,
        ),
        (
            order(CrateRow::new(qty(u32::MAX), vec![components()[1]]), vec![]),
            ConfirmationError::Overflow,
        ),
    ] {
        let mut configured = authority(false, draft);
        assert_eq!(
            configured.review_checkout(Role::Owner, ID, &[], money(0)),
            Err(error)
        );
        assert!(configured.checkout_approvals().is_empty());
        assert_eq!(effects(&configured), (0, 0, 0, 1, 0, 0));
    }
    let draft = order(CrateRow::new(qty(1), components().to_vec()), vec![]);
    let mut configured = authority(false, draft);
    let amounts = configured
        .review_checkout(Role::Owner, ID, &[], money(0))
        .unwrap()
        .amounts()
        .unwrap();
    assert_eq!(
        (
            amounts.exact_packets.numerator(),
            amounts.exact_packets.denominator()
        ),
        (7, 2)
    );
    assert_eq!(
        (amounts.subtotal, amounts.loading, amounts.total),
        (money(450), money(46), money(496))
    );
    assert_eq!(effects(&configured), (0, 0, 0, 1, 0, 0));
}

#[test]
fn replacing_regular_draft_with_crate_invalidates_all_prior_review_paths() {
    let draft = ProvisionalDraft::new(ID, vec![DraftLine::new(CASE, qty(2))]);
    let draft = draft
        .with_customer(distinct_order().customer().clone())
        .with_bill_date(test_bill_date());
    let mut configured = authority(false, draft);
    let legacy = configured.review(Role::Owner, ID).unwrap();
    let named = configured
        .review_named(Role::Owner, ID, money(100))
        .unwrap();
    let product_checkout = configured
        .review_checkout(Role::Owner, ID, &[SaleUnit::Case], money(100))
        .unwrap();
    configured.register_draft(distinct_order()).unwrap();
    for prior in [legacy, named, product_checkout] {
        assert_eq!(
            configured.confirm(Role::Owner, REQUEST, &prior),
            Err(ConfirmationError::StaleReview)
        );
    }
    assert_eq!(effects(&configured), (0, 0, 0, 1, 0, 0));
}
