"use client";

import { createContext, useContext } from "react";

const DraftsOnly = createContext(false);
export const DraftsOnlyProvider = DraftsOnly.Provider;

/** True for CO-2 / DO-2: hide the buttons that post, confirm or send. The database refuses them anyway (migration 089). */
export const useDraftsOnly = () => useContext(DraftsOnly);
