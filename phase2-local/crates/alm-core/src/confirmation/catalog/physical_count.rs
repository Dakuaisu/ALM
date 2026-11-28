//! L11-02, traced to `ALM_Business_Manager.html` `adjustStock` (8184–8264) and `stockOf`
//! (1129–1148). Legacy counts accept finite signed/fractional values, round the delta to
//! hundredths, and use a modal snapshot of stock. This fixture accepts whole packets in
//! `0..=u32::MAX` and uses submission-time stock. Fridge is display-only in both paths.
//! The local FIFO layer for an increase is not a receipt or transfer and makes no claim
//! about legacy valuation.

use std::cmp::Ordering;

use super::{Lot, Product};
use crate::confirmation::ConfirmationFixture;
use crate::{BillDate, ProductId, Role};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[cfg_attr(feature = "demo-fixture", derive(serde::Serialize, serde::Deserialize))]
pub enum StockCountReason {
    CountCorrection,
    DamageOrLeakage,
    Expired,
    TheftOrUnknown,
    OwnUseOrSample,
    Other,
}

/// Owner form submission. `counted` and any supplied `fridge` must be unsigned decimal
/// packet counts after trimming. Omit `fridge` to leave the display count unchanged.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PhysicalCountInput<'a> {
    pub product: ProductId,
    pub counted: &'a str,
    pub fridge: Option<&'a str>,
    pub date: BillDate,
    pub reason: Option<StockCountReason>,
    pub note: Option<&'a str>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
#[cfg_attr(feature = "demo-fixture", derive(serde::Serialize, serde::Deserialize))]
pub struct StockCountMovement {
    pub date: BillDate,
    pub from: u32,
    pub to: u32,
    pub delta: i64,
    pub reason: Option<StockCountReason>,
    pub note: Option<String>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PhysicalCount<'a> {
    pub on_hand: u32,
    pub fridge: u32,
    pub movements: &'a [StockCountMovement],
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PhysicalCountError {
    AccessDenied,
    ProductNotFound,
    InvalidCount,
    InvalidFridgeCount,
    Overflow,
}

#[derive(Clone, Default)]
#[cfg_attr(any(test, feature = "test-support"), derive(Debug, Eq, PartialEq))]
#[cfg_attr(feature = "demo-fixture", derive(serde::Serialize, serde::Deserialize))]
pub(super) struct PhysicalCountState {
    pub(super) fridge: u32,
    pub(super) movements: Vec<StockCountMovement>,
    #[cfg_attr(feature = "demo-fixture", serde(default))]
    pub(super) piece_movements: Vec<(u32, u32, u32)>,
    #[cfg_attr(feature = "demo-fixture", serde(default))]
    pub(super) known_piece_movements: Vec<bool>,
}

impl PhysicalCountState {
    pub(super) fn piece_movement(&self, index: usize) -> Option<(u32, u32, u32)> {
        if self.known_piece_movements.get(index) == Some(&false) {
            None
        } else {
            self.piece_movements.get(index).copied()
        }
    }
}

fn require_owner(role: Role) -> Result<(), PhysicalCountError> {
    crate::permissions::require(role, crate::permissions::Capability::CountStock)
        .map_err(|_| PhysicalCountError::AccessDenied)
}

impl ConfirmationFixture {
    /// Reads the current on-hand and fridge counts and the product's correction history.
    ///
    /// # Errors
    /// Denies Manager before lookup; returns `ProductNotFound` for an unknown product.
    pub fn open_physical_count(
        &self,
        role: Role,
        id: ProductId,
    ) -> Result<PhysicalCount<'_>, PhysicalCountError> {
        require_owner(role)?;
        let product = self
            .catalog
            .products
            .get(&id.value())
            .ok_or(PhysicalCountError::ProductNotFound)?;
        Ok(PhysicalCount {
            on_hand: product.packets(),
            fridge: product.physical_count.fridge,
            movements: &product.physical_count.movements,
        })
    }

    /// Saves a physical count against current stock. An equal count can update the fridge
    /// display independently and does not record a movement or invalidate cancel/undo.
    ///
    /// # Errors
    /// Denies Manager before validation and lookup. Rejects invalid quantities, unknown
    /// products, or movement epoch overflow without applying any changes.
    pub fn submit_physical_count(
        &mut self,
        role: Role,
        input: PhysicalCountInput<'_>,
    ) -> Result<(), PhysicalCountError> {
        require_owner(role)?;
        let target = input
            .counted
            .trim()
            .parse::<u32>()
            .map_err(|_| PhysicalCountError::InvalidCount)?;
        let fridge = input
            .fridge
            .map(|value| value.trim().parse::<u32>())
            .transpose()
            .map_err(|_| PhysicalCountError::InvalidFridgeCount)?;
        let product = self
            .catalog
            .products
            .get_mut(&input.product.value())
            .ok_or(PhysicalCountError::ProductNotFound)?;
        let from = product.packets();
        let pieces = target
            .checked_mul(product.pack.get())
            .ok_or(PhysicalCountError::Overflow)?;
        if pieces != product.stock {
            let mut history = product.physical_count.piece_movements.clone();
            let mut known = (0..history.len())
                .map(|index| {
                    product
                        .physical_count
                        .known_piece_movements
                        .get(index)
                        .copied()
                        .unwrap_or(true)
                })
                .collect::<Vec<_>>();
            for movement in product.physical_count.movements.iter().skip(history.len()) {
                history.push((
                    movement
                        .from
                        .checked_mul(product.pack.get())
                        .ok_or(PhysicalCountError::Overflow)?,
                    movement
                        .to
                        .checked_mul(product.pack.get())
                        .ok_or(PhysicalCountError::Overflow)?,
                    product.pack.get(),
                ));
                known.push(false);
            }
            let epoch = self
                .movement_epoch
                .checked_add(1)
                .ok_or(PhysicalCountError::Overflow)?;
            let movement = StockCountMovement {
                date: input.date,
                from,
                to: target,
                delta: i64::from(target) - i64::from(from),
                reason: input.reason,
                note: input
                    .note
                    .map(str::trim)
                    .filter(|note| !note.is_empty())
                    .map(str::to_owned),
            };
            let previous_pieces = product.stock;
            product.correct_on_hand(pieces, input.date);
            product.physical_count.movements.push(movement);
            history.push((previous_pieces, pieces, product.pack.get()));
            known.push(true);
            product.physical_count.piece_movements = history;
            product.physical_count.known_piece_movements = known;
            self.movement_epoch = epoch;
        }
        if let Some(fridge) = fridge {
            product.physical_count.fridge = fridge;
        }
        Ok(())
    }
}

impl Product {
    fn correct_on_hand(&mut self, target: u32, date: BillDate) {
        match target.cmp(&self.stock) {
            Ordering::Greater => self.lots.push(Lot {
                remaining: target - self.stock,
                pack: self.pack,
                unit_cost: None,
                date: Some(date),
            }),
            Ordering::Less => {
                let mut remaining = self.stock - target;
                // Keep exhausted slots in place: past sales refer to lot indices.
                for index in self.fifo_lot_indices() {
                    let lot = &mut self.lots[index];
                    let taken = remaining.min(lot.remaining);
                    lot.remaining -= taken;
                    remaining -= taken;
                    if remaining == 0 {
                        break;
                    }
                }
            }
            Ordering::Equal => return,
        }
        self.stock = target;
    }
}
