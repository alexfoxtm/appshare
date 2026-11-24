# Changelog

All notable changes to AppShare are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed

- **Mac:** taps and scrolling can reach shared agent windows and floating panels, including untitled windows.

- **Mac:** sideways scrolling in a shared window works again, including on Retina displays.
  The pointer stays where it was after the scroll, and a real scroll on the Mac still stops
  the remote session.
- **Mac:** the full check suite runs again and covers those scoped wheel events (97 checks).
