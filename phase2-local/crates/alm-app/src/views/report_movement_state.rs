use alm_core::BillDate;
use alm_core::confirmation::MovementRange;

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum MovementMode {
    #[default]
    Overview,
    Daily,
    Monthly,
    Register,
}

#[derive(Clone, Copy, Debug, Default)]
pub struct ReportsState {
    pub mode: MovementMode,
    pub date: Option<BillDate>,
}

impl ReportsState {
    pub fn selected(&self, today: BillDate) -> BillDate {
        self.date.unwrap_or(today)
    }

    pub fn change(&mut self, action: &str, today: BillDate) -> Result<(), String> {
        match action {
            "overview" => self.mode = MovementMode::Overview,
            "daily" => self.mode = MovementMode::Daily,
            "monthly" => self.mode = MovementMode::Monthly,
            "register" => self.mode = MovementMode::Register,
            "today" => self.date = Some(today),
            "prev" | "next" => {
                let forward = action == "next";
                let selected = self.selected(today);
                self.date = Some(match self.mode {
                    MovementMode::Overview => return Err("Choose a movement report first.".into()),
                    MovementMode::Monthly => shift_month(selected, forward)?,
                    MovementMode::Daily | MovementMode::Register => shift_day(selected, forward)?,
                });
            }
            _ => return Err("Unknown movement report.".into()),
        }
        Ok(())
    }

    pub fn set_date(&mut self, text: &str) -> Result<(), String> {
        let value = match self.mode {
            MovementMode::Monthly if text.len() == 7 => format!("{text}-01"),
            MovementMode::Daily | MovementMode::Register => text.to_owned(),
            MovementMode::Overview | MovementMode::Monthly => {
                return Err("Pick a valid date.".into());
            }
        };
        self.date = Some(value.parse().map_err(|_| "Pick a valid date.")?);
        Ok(())
    }

    pub fn range(&self, today: BillDate) -> Result<MovementRange, String> {
        let selected = self.selected(today);
        let (start, end) = match self.mode {
            MovementMode::Monthly => (selected.first_of_month(), month_end(selected)?),
            MovementMode::Daily | MovementMode::Register => (selected, selected),
            MovementMode::Overview => return Err("Choose a movement report first.".into()),
        };
        MovementRange::new(start, end).map_err(crate::refusal)
    }
}

fn month_end(date: BillDate) -> Result<BillDate, String> {
    let (year, month, _) = date.parts();
    (28..=31)
        .rev()
        .find_map(|day| BillDate::new(year, month, day).ok())
        .ok_or_else(|| "Date is out of range.".into())
}

fn shift_month(date: BillDate, forward: bool) -> Result<BillDate, String> {
    let (year, month, _) = date.parts();
    let serial = i32::from(year) * 12 + i32::from(month) - 1 + if forward { 1 } else { -1 };
    let year = u16::try_from(serial.div_euclid(12)).map_err(|_| "Date is out of range.")?;
    let month = u8::try_from(serial.rem_euclid(12) + 1).map_err(|_| "Date is out of range.")?;
    BillDate::new(year, month, 1).map_err(|_| "Date is out of range.".into())
}

fn shift_day(date: BillDate, forward: bool) -> Result<BillDate, String> {
    let (year, month, day) = date.parts();
    if forward {
        match BillDate::new(year, month, day + 1) {
            Ok(next) => Ok(next),
            Err(_) => shift_month(date, true),
        }
    } else if day > 1 {
        BillDate::new(year, month, day - 1).map_err(|_| "Date is out of range.".into())
    } else {
        month_end(shift_month(date, false)?)
    }
}
