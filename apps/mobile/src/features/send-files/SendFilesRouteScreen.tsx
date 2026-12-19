import { useIsFocused, useNavigation, usePreventRemove } from "@react-navigation/native";
import type { NavigationProp, RouteProp } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { AccessibilityInfo, ActivityIndicator, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../Stack";
import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { confirm, alert } from "../../components/ui/Dialog";
import {
  applySendFilesTap,
  clearSendFilesAnnouncement,
  createSendFilesModel,
  failHomeFilesPick,
  receiveHomeFiles,
  receiveHomeFilesPick,
  sendFilesView,
  type SendFilesButton,
  type SendFilesModel,
  type SendFilesTap,
} from "./sendFiles";
import type { SendItemState } from "./sendFilesContract";
import {
  adoptHomeFileDrop,
  closeHomeFiles,
  discardHomeFileDrop,
  isSendFilesAvailable,
  openHomeFiles,
  pickHomeFiles,
  removeHomeFile,
  sendHomeFiles,
  stopHomeFiles,
  subscribeHomeFiles,
} from "./sendFilesNative";
import { acceptHomeFiles, consumeSend, type SendSelection } from "./sendFilesSelection";
import { SendFilesView } from "./SendFilesView";

type SendFilesRoute = RouteProp<RootStackParamList, "SendFiles">;

/**
 * The send-files screen for one saved Mac. The route owns the native run:
 * it opens on focus, closes on leave, drops snapshots from any other owner,
 * and keeps a Back while sending behind one confirmation.
 */
export function SendFilesRouteScreen({ route }: { readonly route: SendFilesRoute }) {
  const selection = route.params?.selection;
  if (!selection) return <SendFilesUnavailable />;
  // A press owns its run: a replacement for another Mac never inherits state.
  return (
    <SendFilesSession
      key={`${selection.owner}:${selection.macId}:${selection.revision}`}
      selection={selection}
    />
  );
}

function SendFilesUnavailable() {
  const gt = useGT();
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const leave = () => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };
  return (
    <View className="flex-1 items-center justify-center gap-4 bg-sheet px-8">
      <AppText accessibilityRole="header" className="text-center text-lg font-t3-bold">
        {gt`Can’t send files`}
      </AppText>
      <AppText
        accessibilityLiveRegion="polite"
        className="text-center text-sm text-foreground-muted"
      >
        {gt`Open a saved Mac to send files.`}
      </AppText>
      <Button label={gt`Back`} icon="chevron.left" tone="secondary" onPress={leave} />
    </View>
  );
}

type Phase = "checking" | "open" | "unavailable";

function SendFilesSession({ selection }: { readonly selection: SendSelection }) {
  const gt = useGT();
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const isFocused = useIsFocused();
  const insets = useSafeAreaInsets();
  const [phase, setPhase] = useState<Phase>("checking");
  const [model, setModel] = useState<SendFilesModel | null>(null);
  const [nowMs, setNowMs] = useState(() => Date.now());
  const modelRef = useRef<SendFilesModel | null>(null);
  // Consumed once per press, kept across a blur/focus pair: returning to the
  // route reopens the run, a restored route never starts one.
  const claimed = useRef<SendSelection | null>(null);
  // Whether this run is open right now; late native snapshots after a close
  // must not touch the next run's state.
  const live = useRef(false);
  const lastPick = useRef<"photos" | "files">("files");
  const asking = useRef(false);
  // Android: a dropped file waits for the first snapshot, which proves the
  // native run is open, then is adopted and sent once.
  const dropPending = useRef<string | null>(selection.dropToken ?? null);
  const owner = selection.owner;
  const macName = selection.name;

  const commit = useCallback((next: SendFilesModel | null) => {
    modelRef.current = next;
    setModel(next);
  }, []);

  // A drop that brings no row back has nothing to show in the list: say it
  // failed instead of leaving the screen looking like an ordinary empty run.
  const dropFailed = useCallback(() => {
    alert(gt`Files not sent`, gt`The files you dropped could not be sent.`);
  }, [gt]);

  // Opens when this route is the focused screen and closes when it is removed.
  // A covering route is not an exit: native keeps the run and its picks, and
  // iOS retires an owner for good on close, so it must not be closed and
  // reopened under the same owner. A failed admission shows why instead of a
  // dead screen; the saved-Mac menu only offers this when native has it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- opens and closes the native send run with this route's lifetime
  useLayoutEffect(() => {
    if (!navigation.isFocused()) return;
    if (claimed.current !== selection) {
      if (!consumeSend(selection)) {
        // oxlint-disable-next-line react/set-state-in-effect -- admission is native state outside React; a refused press has no screen
        setPhase("unavailable");
        return;
      }
      claimed.current = selection;
    }
    if (!isSendFilesAvailable()) {
      setPhase("unavailable");
      return;
    }
    const opened = createSendFilesModel(owner);
    commit(opened);
    live.current = true;
    const unsubscribe = subscribeHomeFiles((event) => {
      const accepted = acceptHomeFiles(owner, live.current, event);
      const current = modelRef.current;
      if (!accepted || !current) return;
      const next = receiveHomeFiles(current, accepted, Date.now());
      commit(next);
      setNowMs(Date.now());
      const drop = dropPending.current;
      if (drop !== null) {
        dropPending.current = null;
        void adoptHomeFileDrop(owner, drop)
          .then((ids) => {
            if (ids.length === 0) {
              dropFailed();
              return;
            }
            try {
              sendHomeFiles(owner, ids);
            } catch {
              dropFailed();
            }
          })
          .catch(dropFailed);
      }
    });
    try {
      openHomeFiles(owner, selection.macId, selection.revision);
    } catch {
      live.current = false;
      unsubscribe();
      setPhase("unavailable");
      return;
    }
    setPhase("open");
    return () => {
      live.current = false;
      unsubscribe();
      const drop = dropPending.current;
      dropPending.current = null;
      if (drop !== null) discardHomeFileDrop(drop);
      try {
        closeHomeFiles(owner);
      } catch {
        // A build without the module has nothing to close.
      }
    };
  }, [commit, dropFailed, navigation, owner, selection]);

  // Back, the native swipe and the platform dismissal all pass through
  // usePreventRemove while sending: it puts this route in the PreventRemove
  // context, so native-stack holds the UIKit dismissal instead of popping the
  // screen under JS; the action already remembers which routes were asked.
  const sending = model?.event?.sending === true;
  usePreventRemove(phase === "open" && sending && isFocused, ({ data }) => {
    if (asking.current) return;
    asking.current = true;
    confirm({
      title: gt`Stop sending?`,
      message: gt`Files already sent stay on ${{ macName }}. The rest stop.`,
      confirmText: gt`Stop and leave`,
      cancelText: gt`Keep sending`,
      destructive: true,
      onCancel: () => {
        asking.current = false;
      },
      onConfirm: () => {
        asking.current = false;
        // The run may have finished while the dialog was open; leaving still
        // happens once, and there is nothing left to stop then.
        if (modelRef.current?.event?.sending) {
          try {
            stopHomeFiles(owner);
          } catch {
            // Closing the run on unmount still ends it.
          }
        }
        navigation.dispatch(data.action);
      },
    });
  });

  const leave = useCallback(() => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  }, [navigation]);

  const runTap = (tap: SendFilesTap) => {
    const current = modelRef.current;
    if (!current) return;
    const { model: next, call } = applySendFilesTap(current, tap);
    commit(next);
    if (!call) return;
    try {
      switch (call.kind) {
        case "pick": {
          lastPick.current = call.source;
          void pickHomeFiles(owner, call.source)
            .then((outcome) => {
              if (!live.current) return;
              const latest = modelRef.current;
              if (latest) commit(receiveHomeFilesPick(latest, outcome));
            })
            .catch(() => {
              // A picker that never opened must say so; the list stays.
              if (!live.current) return;
              const latest = modelRef.current;
              if (latest) commit(failHomeFilesPick(latest));
            });
          return;
        }
        case "remove":
          removeHomeFile(owner, call.id);
          return;
        case "send":
          sendHomeFiles(owner, [...call.ids]);
          return;
        case "stop":
          stopHomeFiles(owner);
          return;
      }
    } catch {
      // The facade re-checks the module; a missing one cannot act.
    }
  };

  // A closed link reconnects the same run: both native sides keep the session
  // and its picks until closeHomeFiles, and iOS refuses a retired owner.
  const retry = () => {
    try {
      commit(createSendFilesModel(owner));
      openHomeFiles(owner, selection.macId, selection.revision);
    } catch {
      live.current = false;
      setPhase("unavailable");
    }
  };

  const view = model === null ? null : sendFilesView(model, { macName, nowMs });

  // Announcements are state changes, never each percent, and each one is
  // spoken once: clearing it lets an identical later one speak again.
  const announcement = view?.announcement ?? null;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- speaks a new native state change once and retires it
  useEffect(() => {
    if (!announcement) return;
    AccessibilityInfo.announceForAccessibility(announcement);
    const current = modelRef.current;
    if (current) commit(clearSendFilesAnnouncement(current));
  }, [announcement, commit]);

  if (phase === "checking") {
    return (
      <View className="flex-1 items-center justify-center bg-sheet">
        <ActivityIndicator />
      </View>
    );
  }
  if (phase === "unavailable") return <SendFilesUnavailable />;
  if (view === null) return null;

  const sendingItem = model?.event?.items.find((item) => item.state === "sending");
  const percent =
    sendingItem && sendingItem.bytes !== null && sendingItem.bytes > 0
      ? Math.min(100, Math.max(0, Math.round((sendingItem.sentBytes / sendingItem.bytes) * 100)))
      : null;

  const stateWord = (state: SendItemState): string => {
    switch (state) {
      case "preparing":
        return gt`Preparing`;
      case "ready":
        return gt`Ready`;
      case "sending":
        return gt`Sending`;
      case "sent":
        return gt`Sent`;
      case "unconfirmed":
        return gt`Not confirmed`;
      case "failed":
        return gt`Failed`;
    }
  };

  const buttonAction = (button: SendFilesButton) => {
    switch (button) {
      case "choose-photos":
        return {
          label: gt`Choose Photos`,
          onPress: () => runTap({ kind: "pick", source: "photos" }),
        };
      case "choose-files":
        return {
          label: gt`Choose Files`,
          onPress: () => runTap({ kind: "pick", source: "files" }),
        };
      case "send":
        return { label: gt`Send`, onPress: () => runTap({ kind: "send" }) };
      case "add-more":
        return {
          label: gt`Add More`,
          disabled: view.pickDisabled,
          onPress: () => runTap({ kind: "pick", source: lastPick.current }),
        };
      case "cancel":
        return { label: gt`Cancel`, quiet: true, onPress: leave };
      case "stop":
        return { label: gt`Stop`, quiet: true, onPress: () => runTap({ kind: "stop" }) };
      case "send-remaining":
        return { label: gt`Send Remaining`, onPress: () => runTap({ kind: "send-remaining" }) };
      case "done":
        return { label: gt`Done`, quiet: true, onPress: leave };
      case "send-more":
        return {
          label: gt`Send More`,
          disabled: view.pickDisabled,
          onPress: () => runTap({ kind: "pick", source: lastPick.current }),
        };
      case "try-again":
        return { label: gt`Try Again`, onPress: retry };
    }
  };

  const actions = view.buttons.map(buttonAction);
  const primary = actions[0] ?? { label: gt`Back`, quiet: true, onPress: leave };
  const secondary = actions[1];
  const guidance = [view.detail, view.total, view.timeLeft].filter(
    (line): line is string => line !== null && line !== "",
  );
  const fileRows = view.rows.map((row) => ({
    id: row.id,
    name: row.name,
    detail: row.sentence ?? stateWord(row.state),
    ...(row.canSendAgain
      ? {
          action: {
            label: gt`Send Again`,
            accessibilityLabel: gt`Send ${{ name: row.name }} again`,
            onPress: () => runTap({ kind: "send-again", id: row.id }),
          },
        }
      : row.canRemove
        ? {
            action: {
              label: gt`Remove`,
              accessibilityLabel: gt`Remove ${{ name: row.name }}`,
              onPress: () => runTap({ kind: "remove", id: row.id }),
            },
          }
        : {}),
  }));
  // A row in the same list as the picked files: the browser is a way to look
  // around, not a second set of controls over this send.
  const deviceFilesRow = {
    id: "device-files",
    name: gt`Device files`,
    detail: gt`Browse files stored on this device`,
    action: {
      label: gt`Open`,
      accessibilityLabel: gt`Open device files`,
      onPress: () => navigation.navigate("Files"),
    },
  };

  return (
    <SendFilesView
      title={gt`Send to ${{ macName }}`}
      {...(view.sentence ? { stateLine: view.sentence } : {})}
      {...(view.notice ? { notice: view.notice } : {})}
      guidance={guidance}
      {...(percent !== null && sendingItem
        ? { progress: { label: sendingItem.name, percent } }
        : {})}
      primary={primary}
      {...(secondary ? { secondary } : {})}
      items={[...fileRows, deviceFilesRow]}
      clearance={{ top: insets.top, bottom: insets.bottom, left: insets.left, right: insets.right }}
    />
  );
}
