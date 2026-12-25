# Interface

For the Mac app, the portal and the site.

## Start from the content

- Before drawing, name what the person came to this screen to do. That thing is the largest and the first.
- A section exists because there is something to say in it. Do not add a hero, a row of cards or a chart because
  screens usually have one.
- Different content gets different shapes. A list is often better than a grid of identical cards.
- Space separates and groups. Use the spacing tokens at different levels instead of the same gap everywhere.

## Colour, type and surface

- Use the tokens: `Theme.swift` and `Tokens.swift` in the app, `globals.css` in the portal. No loose hex values.
- One neutral base and one accent, moss, for the action or the state that matters. If everything is green, nothing is.
- Zen Maru Gothic is for the greeting and page titles. Everything else is the system face.
- Few corner radii, used by role. Shadow only for what really sits above the page.
- No gradient, glow, blur, background grid or coloured side stripe as decoration.
- Light and dark are both finished designs. Check both.

## Icons, badges and pictures

- An icon stands for its subject and comes with a label. No sparkles, robots, lightning bolts or emoji.
- A badge or a dot shows a state that exists in the data.
- The stone and the paintings are the only illustrations. Do not generate others.

## Components and states

- On the Mac, dialogs, sheets and alerts use the app's own components, not the system ones.
- Every control does something. If the feature is not there, neither is the button.
- Each view has its empty, loading and error states, in words: what happened and what to do next.
- Rest, hover, pressed, focused and disabled look different from each other.
- Numbers, names and events shown to a person are real, or the view says there are none. Never invented figures,
  quotes or activity.

## Accessibility

- Text contrast at least 4.5:1, or 3:1 from 18 pt up; borders and icons that carry meaning, 3:1. Measure it, on the
  worst spot when there is a picture behind.
- Everything works with the keyboard, in the order it is read, with a visible focus. Escape closes what opened.
- Every control has a name VoiceOver can read. An icon-only button needs one written.
- Colour never carries a meaning alone: add a word, an icon or a shape.
- On the web, use the native element: `button` for an action, `a` for a destination, `label` for a field.
- Text can grow to 200% without being cut.

## Motion

- Movement explains a change of place or state, or it is not there. No endless loops outside the Home scene.
- Honour Reduce Motion and Reduce Transparency. Stop drawing when the window is hidden.

## Small screens (portal and site)

- The narrow layout is designed, not squeezed: columns stack, sizes step down, order follows importance.
- Break where the content stops fitting, not at the width of a phone model.
- Nothing scrolls sideways except a table inside its own container. Touch targets are at least 44 px.

## Before you hand it over

- [ ] Seen running, in light and dark. App: `make snapshots`, and the PNGs were opened.
- [ ] Used from start to end with the keyboard only.
- [ ] Longest text, no data, a lot of data, and both languages.
- [ ] Portal and site: narrow, medium and wide.
