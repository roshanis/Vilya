# vendor

`chart.umd.js` is Chart.js 4.4.1, the file `dist/chart.umd.js` from the npm package `chart.js@4.4.1`, unchanged.
sha256: `74401d738dd3e03ee5dfb3b6841210fe2c4ead8a960c4011ca4ba0b78a9fd8f3`
License: MIT, see `chart.js-LICENSE.md` (the package's `LICENSE.md`).
The file also contains @kurkle/color 0.3.2, a library that Chart.js includes in its build (see the second header comment in the file). License: MIT, see `kurkle-color-LICENSE.md` (the `LICENSE.md` of the npm package `@kurkle/color@0.3.2`).
`build_dashboard.py` copies this file into each dashboard page, so the page draws its charts without a network connection.

To update: download the new `chart.js` package from npm (`npm pack chart.js@<version>`), copy `package/dist/chart.umd.js` and `package/LICENSE.md` here, update the version and sha256 above (`shasum -a 256 chart.umd.js`) and the version marker in `tests/test_dashboard.py`, then run the tests. If the second header comment in the new file names another version of @kurkle/color, replace `kurkle-color-LICENSE.md` with the `LICENSE.md` of that version and update `THIRD_PARTY_NOTICES.md`. The build refuses a file that contains `</script` or `<!--`.
