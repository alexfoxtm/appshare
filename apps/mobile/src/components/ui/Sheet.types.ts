import type { ReactNode } from "react";

export interface SheetProps {
  readonly title: string;
  readonly children: ReactNode;
  readonly onClose: () => void;
  /** Use an in-sheet Android header whose Close action requests dismissal via closing. */
  readonly onAndroidCloseRequest?: () => void;
  /** On the Duo, request dismissal from the native header Close instead of the sheet edge rail. */
  readonly onDuoHeaderCloseRequest?: () => void;
  /** Request dismissal from the content and keep it mounted until onClose. */
  readonly closing?: boolean;
  /** Blocks the close button and the swipe, such as while a submit is in flight. */
  readonly dismissDisabled?: boolean;
}
