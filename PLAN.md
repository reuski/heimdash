# Heimdash interface design

Heimdash puts service links first. At a glance, you should be able to find a familiar service, spot a fault and tell whether the readings are current.

**Keep the layout still.** Update values, marks and emphasis in place. Keep every configured service, metric and plot in the layout through all states. Never sort by health or require interaction to reveal a reading.

## Design references

- **Dystopian science fiction.** Follow the logic of Ron Cobb’s [signs aboard the Nostromo in _Alien_](https://typesetinthefuture.com/2014/12/01/alien/). Give each service state one consistent mark. Reserve warnings for real faults.
- **Cassette futurism.** Borrow the angular forms of [1970s and 1980s hardware](https://cari.institute/aesthetics/cassette-futurism). Use square lamps, straight edges and enough space between groups to distinguish them without boxes.
- **CRT terminals.** The [DEC VT100](https://vt100.net/docs/vt100-ug/chapter3.html#SGR) uses intensity and reverse video for emphasis. Use local monospace fonts throughout, with tabular figures and a stationary underscore after the hostname. Invert the service name on hover or keyboard focus.
- **High-end hi-fi.** Take the [Beocord 8002’s meters and numeric counter](https://beocentral.com/beocord8002) as a cue to pair segmented meters with precise readings. Adapt the [Beocenter 9000’s selective illumination](https://beocentral.com/beocenter9000) by varying brightness while keeping every label visible.

## Composition

1. **Host.** Set the hostname in the largest type, followed by uptime and one field for the online count or update status. Omit the logo, clock and permanent `LIVE` badge.
2. **Services.** Give the launcher about two thirds of a wide screen. Flow the configured order down three columns. Make each entry one link with a bright name, a small state mark and a quieter summary beneath. Outline the whole link on keyboard focus.
3. **Resources.** Stack System and Disks on the right. Reserve hairlines for these two headings. Separate rows with whitespace and align their baselines.

On narrow screens, flow services across rows above the resources. Reduce columns and let labels wrap before shrinking type. Allow vertical scrolling.

## Color and state

Use warm ivory on near-black, muted secondary text and one amber accent for headings, focus and meters. Define colors in [the stylesheet’s `:root`](assets/style.css). Keep surfaces flat. Limit gradients to faint static scanlines and meters. Avoid shadows, glass, emoji and blinking. Respect `prefers-reduced-motion`.

| Signal       | Normal                     | Change in state                                                  |
| ------------ | -------------------------- | ---------------------------------------------------------------- |
| Service      | Green `▪` for reachable    | Hollow `▫` while checking, red `×` and red name when down        |
| Online count | Green when all checks pass | Red when any service is down                                     |
| Resource     | Amber meter                | Yellow `WARN` or red `CRIT` in a reserved four-character space   |
| Hostname     | Amber                      | Echoes the worst resource warning even when the row is offscreen |

Pair color with a mark or text. Include reachability in the link’s accessible text. If a summary fails, leave its line blank and preserve the reachability result. Service and resource health are independent. A critical disk and a green `24/24 ONLINE` can coexist.

**Freshness takes priority over the count.** Use its position for `Static snapshot`, `Checking`, `Updates stale` or `Updates offline`. Dim outdated readings and keep links usable. Restore the count only when service data arrives.

Distinguish empty configuration from failure. Use `No services` in the header and `No mounts` under Disks when those lists are empty.

## Readings and history

Align each value with its label. Below it, give the current meter more width and contrast than the history trace. Reserve the plot area from startup and leave gaps for missing intervals. Mark unknown readings with `--` because an empty meter alone looks like zero.

Keep percentages on a fixed scale. Scale network and disk activity traces to their own peaks. A disk trace can spike with plenty of space free because it measures I/O. See [Display](README.md#display) for each row’s meter, trace and reading.

**Keep PSI visible even at zero.** A busy CPU may be doing useful work. [Linux pressure stall information](https://docs.kernel.org/accounting/psi.html) shows how much time at least one task spent waiting. Show the ten-second stall percentages (`some avg10`) for CPU, memory and I/O together. Meter the highest so contention stands out.

## Reviewing a change

Name the decision a new field helps someone make. If two signals answer the same question, keep the clearer one. Update this document when the rationale changes.

- With 24 short service names and two mounts, aim to fit the dashboard at 1280 × 720 and all links on the first screen at 375 × 812. Let long names and zoom take more space.
- Compare startup, healthy operation, a missing summary, a failed service alongside a critical disk, and reconnection. Verify that links stay put and a metrics update alone cannot restore the online count.
- Tab through a refresh. Check focus, state marks and meter levels in forced colors. At 200% zoom, check for clipped text and horizontal scrolling.
