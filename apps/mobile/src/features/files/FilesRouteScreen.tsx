import type { NavigationProp } from "@react-navigation/native";
import { useNavigation } from "@react-navigation/native";
import type { ProjectEntry } from "@t3tools/contracts";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { View } from "react-native";

import type { RootStackParamList } from "../../Stack";
import { AppBar } from "../../components/ui/AppBar";
import { ScreenContent } from "../../components/ui/ScreenContent";
import { FileTreeBrowser } from "./FileTreeBrowser";
import { listDeviceDirectory } from "./deviceFiles";

const ROOT = "";

type DirectoryState = {
  readonly entries: ReadonlyArray<ProjectEntry>;
  readonly error: string | null;
};

type FilesState = {
  readonly directories: ReadonlyMap<string, DirectoryState>;
  readonly loading: ReadonlySet<string>;
};

type FilesAction =
  | { readonly type: "loading"; readonly path: string }
  | {
      readonly type: "loaded";
      readonly path: string;
      readonly entries: ReadonlyArray<ProjectEntry>;
    }
  | { readonly type: "failed"; readonly path: string; readonly error: string }
  | { readonly type: "reset" };

const INITIAL_STATE: FilesState = { directories: new Map(), loading: new Set() };

function filesReducer(state: FilesState, action: FilesAction): FilesState {
  switch (action.type) {
    case "loading": {
      const loading = new Set(state.loading);
      loading.add(action.path);
      return { ...state, loading };
    }
    case "loaded": {
      const directories = new Map(state.directories);
      directories.set(action.path, { entries: action.entries, error: null });
      const loading = new Set(state.loading);
      loading.delete(action.path);
      return { directories, loading };
    }
    case "failed": {
      const directories = new Map(state.directories);
      directories.set(action.path, {
        entries: directories.get(action.path)?.entries ?? [],
        error: action.error,
      });
      const loading = new Set(state.loading);
      loading.delete(action.path);
      return { directories, loading };
    }
    case "reset":
      return INITIAL_STATE;
  }
}

/**
 * The device files screen: a file tree over the app's Documents directory.
 * Every folder loads when it is first expanded; a failed listing keeps the
 * rows it already had and shows the error above them.
 */
export function FilesRouteScreen() {
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const gt = useGT();
  const [state, setState] = useState<FilesState>(INITIAL_STATE);
  const [expandedPaths, setExpandedPaths] = useState<ReadonlySet<string>>(new Set());
  const [selectedPath, setSelectedPath] = useState<string | null>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [refreshVersion, setRefreshVersion] = useState(0);
  const directories = useRef(state.directories);
  const requests = useRef(new Map<string, number>());

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the loader reads the latest listings without changing identity
  useEffect(() => {
    directories.current = state.directories;
  }, [state.directories]);

  const loadDirectory = useCallback(
    async (path: string, force = false) => {
      if (!force && (directories.current.has(path) || requests.current.has(path))) return;
      const request = (requests.current.get(path) ?? 0) + 1;
      requests.current.set(path, request);
      setState((current) => filesReducer(current, { type: "loading", path }));
      try {
        const entries = await listDeviceDirectory(path);
        if (requests.current.get(path) !== request) return;
        setState((current) => filesReducer(current, { type: "loaded", path, entries }));
      } catch (cause) {
        if (requests.current.get(path) !== request) return;
        const error =
          cause instanceof Error && cause.message.trim().length > 0
            ? cause.message
            : gt`Could not list this folder.`;
        setState((current) => filesReducer(current, { type: "failed", path, error }));
      } finally {
        if (requests.current.get(path) === request && path === ROOT) {
          setIsRefreshing(false);
        }
      }
    },
    [gt],
  );

  /* oxlint-disable react/set-state-in-effect -- the root listing is an external fetch; its loading state is set before awaiting */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- lists the root folder when the screen opens and after a refresh
  useEffect(() => {
    void loadDirectory(ROOT, refreshVersion > 0);
  }, [loadDirectory, refreshVersion]);
  /* oxlint-enable react/set-state-in-effect */

  const refresh = useCallback(() => {
    requests.current.clear();
    directories.current = new Map();
    setState((current) => filesReducer(current, { type: "reset" }));
    setIsRefreshing(true);
    setRefreshVersion((version) => version + 1);
  }, []);

  const loadFromRow = useCallback(
    (path: string, retry?: boolean) => {
      void loadDirectory(path, retry === true);
    },
    [loadDirectory],
  );

  const entries = useMemo(() => {
    const byPath = new Map<string, ProjectEntry>();
    for (const directory of state.directories.values()) {
      for (const entry of directory.entries) byPath.set(entry.path, entry);
    }
    return [...byPath.values()];
  }, [state.directories]);

  const loadedDirectories = useMemo(() => new Set(state.directories.keys()), [state.directories]);

  const searchResultPaths = useMemo(() => {
    const query = searchQuery.trim().toLocaleLowerCase();
    if (query.length === 0) return null;
    return new Set(
      entries
        .filter((entry) => entry.path.toLocaleLowerCase().includes(query))
        .map((entry) => entry.path),
    );
  }, [entries, searchQuery]);

  const revealSelection = useCallback((path: string | null) => {
    if (path === null) return;
    const parts = path.split("/");
    setExpandedPaths((current) => {
      const next = new Set(current);
      for (let index = 1; index < parts.length; index += 1) {
        next.add(parts.slice(0, index).join("/"));
      }
      return next;
    });
  }, []);

  const leave = useCallback(() => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  }, [navigation]);

  const rootError = state.directories.get(ROOT)?.error ?? null;
  const directoryErrors = useMemo(() => {
    const errors = new Map<string, string>();
    for (const [path, directory] of state.directories) {
      if (path !== ROOT && directory.error !== null) errors.set(path, directory.error);
    }
    return errors;
  }, [state.directories]);

  return (
    <View className="flex-1 bg-sheet">
      <AppBar
        title={gt`Files`}
        onClose={leave}
        hideBottomBorder
        matchSearchSurface
        search={{
          value: searchQuery,
          onChangeText: setSearchQuery,
          placeholder: gt`Search files`,
          closeAccessibilityLabel: gt`Close file search`,
          clearAccessibilityLabel: gt`Clear file search`,
          mode: "inline",
        }}
      />
      <ScreenContent>
        <FileTreeBrowser
          revealSelection={revealSelection}
          expandedPaths={expandedPaths}
          setExpandedPaths={setExpandedPaths}
          entries={entries}
          error={rootError}
          directoryErrors={directoryErrors}
          isPending={state.loading.has(ROOT)}
          isRefreshing={isRefreshing}
          searchQuery={searchQuery}
          searchResultPaths={searchResultPaths}
          searchTruncated={false}
          selectedPath={selectedPath}
          loadedDirectories={loadedDirectories}
          loadingDirectories={state.loading}
          onLoadDirectory={loadFromRow}
          onRefresh={refresh}
          onSelectFile={setSelectedPath}
        />
      </ScreenContent>
    </View>
  );
}
