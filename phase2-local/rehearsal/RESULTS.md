# Local shop-day results — 30 April 2025

Two completed local rehearsals, each with a fresh journal, reproduced the same observations. Expected figures come from the sealed [OPENING.md](OPENING.md); actuals are from the supplied run evidence. Amounts are in paise unless stated otherwise.

| Check | Expected | Run 1 actual | Run 2 actual | Difference |
|---|---|---|---|---|
| Receive 3 packets | 8 pc on hand, value 3,000 | 8 pc; 3,000 | 8 pc; 3,000 | None |
| PO rate and receipt field | Effective PO rate 800 per packet | Order 800; raw receipt field 0; FIFO lot B cost 800 per packet | Order 800; raw receipt field 0; FIFO lot B cost 800 per packet | Raw field is 800 below effective rate; FIFO cost matches |
| Credit bill #1 | Active; total 1,924, loading 224, FIFO cost 1,000 | Active; 1,924 / 224 / 1,000 | Active; 1,924 / 224 / 1,000 | None |
| Standalone receipt and cash bill #2 | Udhaar 1,224; #2 total 1,349; cash rises to 2,049, then returns to 700 on cancellation | Udhaar 1,224; #2 1,349, cancelled; cash 2,049 → 700 | Udhaar 1,224; #2 1,349, cancelled; cash 2,049 → 700 | None |
| Closing stock and ordinary reconciliation | A=0, B=5 pc, FIFO value 2,000; 1,924 = 700 + 1,224 | A=0, B=5 pc, value 2,000; reconciles | A=0, B=5 pc, value 2,000; reconciles | None |
| Intrastate GST | Gross 23,600; taxable 20,000; CGST/SGST 1,800 each; IGST 0 | 23,600 / 20,000 / 1,800 each / 0 | 23,600 / 20,000 / 1,800 each / 0 | None |
| Day close | New close saved; counted cash 700, cash difference 0 | Saved; 700 / 0 | Saved; 700 / 0 | None |
| Manager wire | Operational data available; no named forbidden keys | Operational; no named forbidden keys | Operational; no named forbidden keys | None for the checked keys |
| GST isolation and online close | No third ordinary invoice; stock, receipts and udhaar unchanged by GST; online 0 | Matched; online 0 | Matched; online 0 | None |
| Alternative correction, nonzero expenses, SQL and devices | Outside this scenario | Not tested | Not tested | No conclusion |
| Manual GUI | Manager quantity-only controls and privacy; Owner GST screen and reconciliation after reopen | Not tested | Not tested | Untested; wire evidence is not GUI evidence |

The zero is a **raw receipt-field discrepancy** relative to the effective PO rate, not an incorrect stock value or a proven defect. Both runs valued lot B at 800 per packet and matched the expected inventory values. Both example runs exited **1** after reopening and reconciling the journal. The example is opt-in, not a mandatory test.
