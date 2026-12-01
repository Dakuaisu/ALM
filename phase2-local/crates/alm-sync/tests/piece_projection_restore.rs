#![forbid(unsafe_code)]

mod conformance;
mod differential;
mod pg_authority;

use std::num::NonZeroU32;

use alm_core::confirmation::demo_fixture::{directory, fixture, seed_purchasing};
use alm_core::confirmation::{ConfirmationFixture, ProductTerms};
use alm_core::{DraftId, Money, ProductId, Role};
use alm_sync::{LocalAuthority, Outcome, RequestId, SalesAuthority};
use differential::script::{Bill, CUSTOMER, For, LIME, mixed_sale};

#[test]
#[ignore = "requires local ALM_PG_URL"]
fn postgres_owner_book_restores_loose_piece_allocation() {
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
    let local = LocalAuthority::new(shop, directory());
    let Some(mut database) = pg_authority::PgAuthority::connect(&local) else {
        return;
    };
    let before = database.pull(Role::Owner, None).unwrap().snapshot.unwrap();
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
    let request = RequestId::new("piece-projection-restore").unwrap();
    assert!(matches!(
        database.submit(Role::Owner, &request, &intent).unwrap(),
        Outcome::Sale(receipt) if receipt.total.minor_units() == 5_050
    ));
    let book = database
        .pull(Role::Owner, None)
        .unwrap()
        .snapshot
        .unwrap()
        .owner
        .unwrap()
        .book;
    let product = ProductId::new(LIME);
    let expected_pieces = book
        .products
        .iter()
        .find(|p| p.id == LIME)
        .unwrap()
        .piece_qty;
    let (mut restored, cashbook) = ConfirmationFixture::from_owner_book(&book).unwrap();
    assert_eq!(
        restored.product_stock_pieces(product),
        Some(expected_pieces)
    );
    let restored_book = restored.owner_book(Role::Owner, &cashbook).unwrap();
    assert_eq!(restored_book.sales, book.sales);
    restored.cancel_sale(Role::Owner, DraftId::new(71)).unwrap();
    assert_eq!(
        restored.product_stock_pieces(product),
        Some(expected_pieces + 1)
    );
    restored
        .undo_cancel_sale(Role::Owner, DraftId::new(71))
        .unwrap();
    assert_eq!(
        restored.product_stock_pieces(product),
        Some(expected_pieces)
    );
}
