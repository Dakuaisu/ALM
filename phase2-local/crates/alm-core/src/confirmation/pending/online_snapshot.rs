use super::{InvalidStoredText, ProposedPayment, Review, decode_undated};
use crate::confirmation::{ReceiptMode, posting};

pub(super) fn decode(snapshot: &str) -> Result<Review, InvalidStoredText> {
    let invalid = || InvalidStoredText;
    let dated = snapshot.strip_prefix("6|").ok_or_else(invalid)?;
    let mut review = decode_dated(dated)?;
    if !matches!(review.payment, ProposedPayment::Named(_)) {
        return Err(invalid());
    }
    posting::validate_bill(&review.draft).map_err(|_| invalid())?;
    review.payment_mode = ReceiptMode::Online;
    Ok(review)
}

pub(super) fn decode_dated(dated: &str) -> Result<Review, InvalidStoredText> {
    let (date, payload) = dated.split_once('|').ok_or(InvalidStoredText)?;
    let date = date.parse().map_err(|_| InvalidStoredText)?;
    let mut review = decode_undated(payload)?;
    review.draft = review.draft.with_bill_date(Some(date));
    Ok(review)
}
