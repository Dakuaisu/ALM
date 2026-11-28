#![forbid(unsafe_code)]

mod conformance;
mod differential;
mod pg_authority;

use std::num::NonZeroU32;

use alm_core::confirmation::ProductTerms;
use alm_core::confirmation::demo_fixture::{directory, fixture, seed_purchasing};
use alm_core::{DraftId, Money, ProductId, Role};
use alm_sync::{Intent, LocalAuthority, Outcome, RequestId, SalesAuthority};
use differential::script::{Bill, CUSTOMER, For, LIME, mixed_sale};

fn local() -> LocalAuthority {
    let mut shop = fixture().unwrap();
    seed_purchasing(&mut shop).unwrap();
    shop.set_checkout_product(
        ProductId::new(LIME),
        ProductTerms {
            pack: NonZeroU32::new(3).unwrap(),
            piece_price: Money::from_minor_units(5_000),
            case_price: Money::from_minor_units(12_050),
        },
    )
    .unwrap();
    let mut authority = LocalAuthority::new(shop, directory()).with_clock(|| 1_700_000_000_000);
    authority.set_role_caller(Role::Owner, "dec035-device", "dec035-owner");
    authority.set_role_caller(Role::Manager, "dec035-device", "dec035-manager");
    authority
}

fn per_bill_rounding<A: SalesAuthority>(authority: &mut A) {
    let before = authority.pull(Role::Owner, None).unwrap().snapshot.unwrap();
    let balance = before
        .customers
        .iter()
        .find(|c| c.id == CUSTOMER.0)
        .unwrap()
        .balance;
    for id in 1..=3 {
        let bill = Bill {
            draft: id,
            to: For::Customer(CUSTOMER),
            lines: &[],
            date: "2025-04-30",
            paid: 0,
            loading: 149,
        };
        let intent = mixed_sale(
            &before,
            &bill,
            &[(Some("One piece"), 5_000, 1, &[(LIME, 1, true)])],
        );
        let request = RequestId::new(&format!("dec035-{id}")).unwrap();
        let result = authority.submit(Role::Manager, &request, &intent).unwrap();
        assert!(matches!(result, Outcome::Sale(receipt) if receipt.total.minor_units() == 5_050));
        assert_eq!(
            authority.submit(Role::Manager, &request, &intent),
            Ok(result)
        );
    }
    let owner = authority.pull(Role::Owner, None).unwrap().snapshot.unwrap();
    let after = owner
        .customers
        .iter()
        .find(|c| c.id == CUSTOMER.0)
        .unwrap()
        .balance;
    assert_eq!(after.minor_units() - balance.minor_units(), 15_150);
    assert_eq!(
        owner
            .sales
            .iter()
            .filter(|sale| (1..=3).contains(&sale.draft_id.value())
                && sale.total.minor_units() == 5_050)
            .count(),
        3
    );
    let manager = authority
        .pull(Role::Manager, None)
        .unwrap()
        .snapshot
        .unwrap();
    assert_eq!(manager.customers, owner.customers);
    assert!(manager.owner.is_none());
    assert_eq!(
        manager
            .manager
            .unwrap()
            .book
            .sales
            .iter()
            .filter(|sale| (1..=3).contains(&sale.draft.value()))
            .count(),
        3
    );
}

#[test]
fn local_rounds_each_loose_piece_bill_before_adding_balances() {
    per_bill_rounding(&mut local());
}

#[test]
fn postgres_rounds_each_loose_piece_bill_before_adding_balances() {
    if let Some(mut authority) = pg_authority::PgAuthority::connect(&local()) {
        per_bill_rounding(&mut authority);
    }
}

#[test]
fn differential_loose_piece_edit_cancel_and_restore() {
    let Some(mut pair) = differential::Pair::new_with("dec035", |shop| {
        shop.set_checkout_product(
            ProductId::new(LIME),
            ProductTerms {
                pack: NonZeroU32::new(3).unwrap(),
                piece_price: Money::from_minor_units(5_000),
                case_price: Money::from_minor_units(12_050),
            },
        )
        .unwrap();
    }) else {
        return;
    };
    let before = pair.core();
    let bill = Bill {
        draft: 71,
        to: For::Customer(CUSTOMER),
        lines: &[],
        date: "2025-04-30",
        paid: 1,
        loading: 149,
    };
    let intent = mixed_sale(
        &before,
        &bill,
        &[(Some("One piece"), 5_000, 1, &[(LIME, 1, true)])],
    );
    assert!(
        matches!(pair.run(Role::Manager, "post", &intent), Some(Outcome::Sale(r)) if r.total.minor_units() == 5_050)
    );
    let draft = DraftId::new(71);
    assert!(
        matches!(pair.run(Role::Manager, "edit", &Intent::EditSale { draft, lines: vec![(2, 5_000)] }), Some(Outcome::Sale(r)) if r.total.minor_units() == 10_099)
    );
    assert!(
        pair.run(Role::Manager, "cancel", &Intent::CancelSale { draft })
            .is_some()
    );
    assert!(
        pair.owner("restore", &Intent::RestoreSale { draft })
            .is_some()
    );
    pair.finish();
}
