# End-to-end checks

`pilot` uses Snapper the way a person does, with the real mouse and keyboard, and
judges it by what comes out. Its test page has a colour for every position, so a
capture is right or wrong by its pixels.

    swift build --package-path e2e -c release
    e2e/.build/release/pilot list
    e2e/.build/release/pilot run area-capture --app /Applications/Snapper.app

**It erases Snapper's settings and History and takes over the mouse.** It runs only
on GitHub's Macs or from an account named `snapper-test`, signed in with the screen
unlocked. There, give Snapper and `pilot` Accessibility, and Snapper Screen Recording.

Each journey leaves a video, a log, timings and the files Snapper made in
`e2e-results/`. On GitHub they are attached to the run.

## Adding a journey

- Wait for things to happen instead of sleeping, and never retry a failure away.
- Before relying on it, break the app on the path the journey takes and see it fail.
- If Snapper is wrong, keep the check and fix Snapper.

Never register a Mac of your own as a runner for this repository. It is public, so
a pull request from a fork could run anything on it.
