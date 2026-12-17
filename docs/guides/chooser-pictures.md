# Choosing a window from the pictures already held

When you pick a window, the chooser sends the choice with the pictures it is already holding. In 0.7.0 a pick that used to do nothing now opens the window.

## What changed

- Tapping a row in the window chooser sends your choice. Before, the press could fail silently because it asked the picture store for something it does not have.
- The chooser does not have to fetch the pictures again to send the choice. What you were looking at is what is sent.

## What you see

- Rows show the app icons and stills that were loaded for this list.
- A row whose picture could not be loaded still shows its name, and you can still choose it.
- The list is refreshed when you open the chooser again.

See also [Window stills](./window-stills.md).
