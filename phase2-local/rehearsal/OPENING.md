# Synthetic shop day: sealed opening sheet and transaction script

Prepared before running the rehearsal. This is a paper calculation in integer paise, not an application export. Use a new local shop every time. No real people, tax IDs, account logins or payment instruments. Fixed business day: 30 April 2025; the fixture clock makes that day “today”.

**Owner opening sheet.** One test product, two pieces per packet. Lot A (older): one packet, 2 pieces, cost 600 paise per packet = 600 paise on hand. An existing unreceived PO for three packets at 800 paise per packet will supply lot B. Selling rate 1,200 paise per packet. A crate named One Loose contains one piece and sells for 500 paise. Shop loading is 149 paise per packet. One named test customer starts with zero balance. No previous sales, cash, receipts or GST invoices. First ordinary invoice is #1.

| Step | Action, in order | Independently calculated checkpoint |
|---|---|---|
| 1 | Manager receives three packets against the existing PO, entering quantity only. | A=2 pc, B=6 pc; total 8 pc worth 3,000 paise. |
| 2 | Manager posts #1 on credit: one regular packet plus one One Loose crate, paid zero. | 3 pc = 1.5 packets. Loading = 149 × 1.5 = 223.5 paise, rounded **once, half up**, to 224. Total = 1,200 + 500 + 224 = **1,924**. FIFO consumes A=2 and B=1, cost 600+400=1,000. B=5 pc remain. |
| 3 | Record standalone partial receipt of 700 paise in cash from that customer. | Cash 700; udhaar 1,924 − 700 = **1,224**. |
| 4 | Post #2, one regular packet, 1,349 paise fully paid in cash. | 1,200+149=1,349. Cash temporarily 2,049; debt unchanged. B=3 pc worth 1,200. |
| 5 | Manager cancels #2, retaining its number. | Reverse its 1,349 cash and restore its 2 pieces to B. #1 active; #2 cancelled; no third ordinary invoice. |
| 6 | Keep a standalone intrastate GST invoice in the Owner GST book: two at 11,800 paise inclusive, 18%. | Gross 23,600; taxable 20,000; central and state tax 1,800 each. No stock, cash, ordinary invoice or customer balance effect. |
| 7 | As Manager close today with counted cash 700, online zero and expenses zero. Reopen the saved local shop as Owner and reconcile. | Cash difference zero. Closing A=0, B=5 pc (2 packets + 1 pc), FIFO value 5 × 400 = **2,000**. Net ordinary sales 1,924 = cash 700 + udhaar 1,224. |

Manager should see quantities, selling totals, receipt and balance but not buying rates, lot costs/allocations, margin or profit. A mismatch is a finding: retain this sheet and record the observed result separately.
