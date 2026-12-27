# fstrength

A finger trainer for climbers, built around no-hangs, written in Odin and run as a web app on the phone.
Light holds (about 40% of max on a hangboard, or a set weight on a portable board), 10 s on and 50 s off per hand, 10 minutes, twice a day, six hours apart.

It also has a max test and heavy hangs, two days apart. Both follow the protocols in [Effects of Different Loading Programs on Finger Strength in Rock Climbers](https://doi.org/10.1186/s40798-024-00793-7), where doing both kinds of training gained the most:

- Max test: hold a weight for 7 s, rest 2 min, add up to 5 kg, until one is too heavy. At most 8 tries.
- Heavy hangs: 6 holds of 10 s at 85, 90 or 95% of that max, 2 min rest. They open up once you can hold your bodyweight on 20 mm.

## Build

Needs PowerShell 7 and Odin (`winget install odin-lang.Odin`).

    .\build.ps1          # run the tests, build into docs/
    .\build.ps1 -Serve   # the same, then serve http://localhost:8080

The browser tests drive `docs/` in Microsoft Edge:

    py -m pip install playwright
    py tests/browser_test.py

`docs/` is build output. Edit `source/` and `web/`, never `docs/`.

## Put it on an iPhone

1. Push, then on GitHub open Settings > Pages and deploy from branch `main`, folder `/docs`.
2. Open the Pages address in Safari, tap Share, then Add to Home Screen.

HTTPS is required: without it iOS allows neither offline use nor keeping the screen on.
After an update, open the app twice: the first time fetches the new version, the second shows it.

## Layout

- `source/training`: the plan, timer, schedule and saved data. No browser code, tested natively.
- `source/web`: app state, actions and the HTML views, compiled to wasm.
- `tests/`: browser tests for the whole app.
- `web/`: page shell, styles, icons, offline worker, and `bridge.js`, which connects Odin to the browser.

History is stored only on the phone, under `fstrength.v1` in the browser's local storage.
