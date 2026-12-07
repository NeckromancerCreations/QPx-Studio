QPx Studio 1.1
==============
A point and click front end for QPxTool 0.8.1, built for a Plextor PX-760A.

Start it: double click "QPx Studio.cmd" and approve the administrator prompt.

Tabs
  Drive     model, firmware, discs loaded, hours used, supported features, disc info
  Settings  every Plextor setting with presets; Silent mode is locked off
  Scan      quality scans with live graphs and a PASS / MARGINAL / FAIL verdict
  History   every saved scan; Ctrl+click rows and press Compare to overlay burns
  Burn      a queue of ISOs: burn + verify at your speed rules (DL 4x, SL 8x), scan, eject, next disc
  Library   every disc you have scanned, its health over time, where it is kept, rescan reminders
  Rip       read a disc to ISO with SpeedRead on, verify, and a list of any unreadable sectors

New in 1.1
  * Read transfer rate and Time Analyser (pit and land timing) tests
  * Cross check: scan the same disc on both drives and overlay the results
  * HTML report for every scan (report.html in the scan folder, or Open report in History)
  * Windows notifications and sounds when burns, scans and rips finish (toggles in the top bar)

Pass rules (DVD): FAIL if POF or UNCR is above 0. MARGINAL if PI8 max is over 280 or PIF max over 4.
Pass rules (CD):  FAIL if E32 or UNCR is above 0. MARGINAL if BLER max is over 220 or E22 above 0.

Saved scans live in the Scans folder: summary.json, points.csv (every block), bins.csv, chart.png, qscan_output.txt.

Changes to QPxTool itself (qscan 0.7.2-mike1)
  * stop a running test cleanly by creating a stop file (QPX_STOPFILE), used by the Stop button
  * live output is flushed so graphs update while scanning
  * fixed the CD summary printing E21 in the E12 column

QPxTool is GPL v2 software by Gennady "ShultZ" Kozlov. QPx Studio and these changes are GPL v2 too.

QPxTool is not included. Get it from the QPxTool project (qpxtool on SourceForge) and put these files in its folder.

## Setup
Run QPx-Studio-Setup-Check.exe from the same folder as the program. It shows what is missing and has a button to get each item.
