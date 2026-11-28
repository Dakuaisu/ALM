use std::num::NonZeroU32;

use alm_core::confirmation::{ConfirmationError, ConfirmationFixture, PieceDemand};
use alm_core::{DraftId, DraftLine, Money, ProductId, ProvisionalDraft, Role, SaleUnit};

#[test]
fn piece_demand_keeps_loose_pieces_and_frozen_pack() {
    let demand = PieceDemand::new(
        ProductId::new(7),
        NonZeroU32::new(2).unwrap(),
        SaleUnit::Piece,
        NonZeroU32::new(3).unwrap(),
    )
    .unwrap();
    assert_eq!(demand.pieces(), 2);
    assert_eq!(demand.whole_packets(), 0);
    assert_eq!(demand.loose_pieces(), 2);
    assert_eq!(demand.pack().get(), 3);
}

#[test]
fn case_demand_checks_piece_overflow() {
    let result = PieceDemand::new(
        ProductId::new(7),
        NonZeroU32::new(u32::MAX).unwrap(),
        SaleUnit::Case,
        NonZeroU32::new(2).unwrap(),
    );
    assert_eq!(result, Err(ConfirmationError::Overflow));
}

#[test]
fn review_demands_convert_packet_lines_using_supplied_snapshot() {
    let product = ProductId::new(7);
    let id = DraftId::new(1);
    let mut fixture = ConfirmationFixture::new(product, 10, Money::from_minor_units(100)).unwrap();
    fixture
        .register_draft(ProvisionalDraft::new(
            id,
            vec![DraftLine::new(product, NonZeroU32::new(2).unwrap())],
        ))
        .unwrap();
    let review = fixture.review(Role::Owner, id).unwrap();

    let demands = review
        .piece_demands_with_packs(&[NonZeroU32::new(3).unwrap()])
        .unwrap();

    assert_eq!(demands[0].product(), product);
    assert_eq!(demands[0].pieces(), 6);
    assert_eq!(demands[0].whole_packets(), 2);
    assert_eq!(demands[0].pack().get(), 3);
}
