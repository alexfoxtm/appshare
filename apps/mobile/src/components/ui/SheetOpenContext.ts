import { createContext } from "react";

/** False while the sheet content is hidden: it is closing, or another modal covers it. */
export const SheetOpenContext = createContext(true);

/**
 * True only when the sheet is gone for good. A covering modal can make the
 * sheet disappear temporarily, so did-disappear alone does not retire it.
 */
export const SheetRetiredContext = createContext(false);
