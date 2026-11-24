# Changelog

All notable changes to AppShare are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- **Galaxy and iPad:** Switch Window lists the shared Mac app's windows and changes the picture on the existing connection.

### Fixed

- **Galaxy and iPad:** Choose App now tries to open the main window of a running Mac menu bar app when it has no window.

- **Galaxy and iPad:** AppShare follows newly visible windows of the shared Mac app, including reopened windows and windows that Accessibility cannot list.

- **Galaxy and iPad:** Panel clicks can follow a sibling that gains focus while already in front.
  Expired Choose App offers no longer delay the switch. On iPad, an incoming follow cannot replace
  an explicit window choice.

- **Mac:** taps and scrolling can reach shared agent windows and floating panels, including untitled windows.

- **Mac:** sideways scrolling in a shared window works again, including on Retina displays.
  The pointer stays where it was after the scroll, and a real scroll on the Mac still stops
  the remote session.
- **Mac:** the full check suite runs again and covers those scoped wheel events (97 checks).
