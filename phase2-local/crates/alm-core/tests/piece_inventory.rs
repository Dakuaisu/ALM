use std::num::NonZeroU32;

use alm_core::confirmation::manual_cashbook::ManualCashBook;
use alm_core::confirmation::{
    ConfirmationFixture, LineEdit, PhysicalCountInput, ProductTerms, RequestId,
};
use alm_core::{
    BillDate, CrateComponent, CrateRow, DraftCustomer, DraftCustomerId, DraftId, Money, ProductId,
    ProvisionalDraft, Role, SaleUnit,
};

#[test]
fn loose_crate_post_and_cancel_preserve_piece_stock() {
    let product = ProductId::new(1);
    let mut fixture = ConfirmationFixture::with_ordered_lots(
        product,
        &[(10, Money::from_minor_units(100))],
        Money::from_minor_units(300),
    )
    .unwrap();
    fixture
        .set_checkout_product(
            product,
            ProductTerms {
                pack: NonZeroU32::new(3).unwrap(),
                piece_price: Money::from_minor_units(100),
                case_price: Money::from_minor_units(300),
            },
        )
        .unwrap();
    let id = DraftId::new(1);
    let mut draft = ProvisionalDraft::new(id, vec![])
        .with_customer(DraftCustomer::Selected {
            id: DraftCustomerId::new("buyer".into()),
            name: "Buyer".into(),
        })
        .with_bill_date(Some(BillDate::new(2025, 4, 30).unwrap()));
    draft.add_crate_row(
        CrateRow::new(
            NonZeroU32::new(1).unwrap(),
            vec![CrateComponent::new(
                product,
                NonZeroU32::new(1).unwrap(),
                SaleUnit::Piece,
            )],
        )
        .with_price("Single".into(), Money::from_minor_units(100)),
    );
    fixture.register_draft(draft).unwrap();
    let review = fixture
        .review_named(Role::Owner, id, Money::from_minor_units(1))
        .unwrap();
    fixture
        .confirm(Role::Owner, RequestId::new(1), &review)
        .unwrap();
    assert_eq!(fixture.product_stock_pieces(product), Some(29));
    fixture.cancel_sale(Role::Owner, id).unwrap();
    assert_eq!(fixture.product_stock_pieces(product), Some(30));
    fixture.undo_cancel_sale(Role::Owner, id).unwrap();
    assert_eq!(fixture.product_stock_pieces(product), Some(29));

    fixture
        .edit_posted_lines(
            Role::Owner,
            id,
            &[LineEdit {
                quantity: NonZeroU32::new(2).unwrap(),
                price: Money::from_minor_units(100),
            }],
        )
        .unwrap();
    assert_eq!(fixture.product_stock_pieces(product), Some(28));

    fixture
        .set_checkout_product(
            product,
            ProductTerms {
                pack: NonZeroU32::new(6).unwrap(),
                piece_price: Money::from_minor_units(100),
                case_price: Money::from_minor_units(600),
            },
        )
        .unwrap();
    assert_eq!(fixture.product_stock_pieces(product), Some(28));

    let book = fixture
        .owner_book(Role::Owner, &ManualCashBook::default())
        .unwrap();
    assert_eq!(book.sales[0].cost, Some(Money::from_minor_units(67)));
    assert_eq!(
        book.sales[0].allocations[0].cost,
        Some(Money::from_minor_units(67))
    );
    let encoded = alm_core::projection::book::to_json(&book);
    let manager = alm_core::projection::book::manager_json(&encoded);
    assert!(manager["products"][0]["lots"].is_null());
    assert!(manager["sales"][0]["allocations"].is_null());
    assert!(manager["sales"][0]["cost"].is_null());
    let decoded = alm_core::projection::book::from_json(&encoded).unwrap();
    let (mut restored, _) = ConfirmationFixture::from_owner_book(&decoded).unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(28));
    restored
        .edit_posted_lines(
            Role::Owner,
            id,
            &[LineEdit {
                quantity: NonZeroU32::new(3).unwrap(),
                price: Money::from_minor_units(100),
            }],
        )
        .unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(27));
    let edited = restored
        .owner_book(Role::Owner, &ManualCashBook::default())
        .unwrap();
    assert_eq!(edited.sales[0].cost, Some(Money::from_minor_units(100)));
    restored.cancel_sale(Role::Owner, id).unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(30));
    restored.undo_cancel_sale(Role::Owner, id).unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(27));
    restored
        .submit_physical_count(
            Role::Owner,
            PhysicalCountInput {
                product,
                counted: "4",
                fridge: None,
                date: BillDate::new(2025, 5, 1).unwrap(),
                reason: None,
                note: None,
            },
        )
        .unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(24));
    let book = restored
        .owner_book(Role::Owner, &ManualCashBook::default())
        .unwrap();
    assert_eq!(book.products[0].count_pieces, vec![Some((27, 24, 6))]);
}

#[test]
fn legacy_book_uses_checkout_pack_to_migrate_packet_stock() {
    let product = ProductId::new(1);
    let mut fixture = ConfirmationFixture::new(product, 10, Money::from_minor_units(300)).unwrap();
    fixture
        .set_checkout_product(
            product,
            ProductTerms {
                pack: NonZeroU32::new(3).unwrap(),
                piece_price: Money::from_minor_units(100),
                case_price: Money::from_minor_units(300),
            },
        )
        .unwrap();
    let book = fixture
        .owner_book(Role::Owner, &ManualCashBook::default())
        .unwrap();
    let mut json = alm_core::projection::book::to_json(&book);
    let row = json["products"][0].as_object_mut().unwrap();
    row.remove("piece_qty");
    row.remove("pack_size");
    row.get_mut("lots").unwrap().as_array_mut().unwrap()[0]
        .as_array_mut()
        .unwrap()
        .truncate(3);
    let decoded = alm_core::projection::book::from_json(&json).unwrap();
    let (restored, _) = ConfirmationFixture::from_owner_book(&decoded).unwrap();
    assert_eq!(restored.product_stock_pieces(product), Some(30));
    assert_eq!(restored.product_stock(product), Some(10));
}

#[test]
fn whole_packet_edit_preserves_exact_fifo_basis_across_lots() {
    use alm_core::DraftLine;
    let product = ProductId::new(1);
    let id = DraftId::new(42);
    let mut fixture = ConfirmationFixture::with_ordered_lots(
        product,
        &[
            (5, Money::from_minor_units(7000)),
            (1, Money::from_minor_units(6500)),
        ],
        Money::from_minor_units(10000),
    )
    .unwrap();
    let draft = ProvisionalDraft::new(
        id,
        vec![DraftLine::new(product, NonZeroU32::new(6).unwrap())],
    )
    .with_customer(DraftCustomer::Selected {
        id: DraftCustomerId::new("buyer".into()),
        name: "Buyer".into(),
    })
    .with_bill_date(Some(BillDate::new(2025, 4, 30).unwrap()));
    fixture.register_draft(draft).unwrap();
    let review = fixture
        .review_named(Role::Owner, id, Money::from_minor_units(1))
        .unwrap();
    fixture
        .confirm(Role::Owner, RequestId::new(42), &review)
        .unwrap();
    fixture
        .edit_posted_lines(
            Role::Owner,
            id,
            &[LineEdit {
                quantity: NonZeroU32::new(6).unwrap(),
                price: Money::from_minor_units(10000),
            }],
        )
        .unwrap();
    let book = fixture
        .owner_book(Role::Owner, &ManualCashBook::default())
        .unwrap();
    assert_eq!(book.sales[0].cost, Some(Money::from_minor_units(41500)));
}
