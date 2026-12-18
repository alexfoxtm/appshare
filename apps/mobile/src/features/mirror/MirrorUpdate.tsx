import { useEffect, useRef, useState } from "react";
import { AccessibilityInfo, AppState, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { mirrorStatusCopy } from "./mirrorCopy";
import type { MirrorPanelPadding, MirrorRect } from "./mirrorLayout";
import {
  deriveMirrorNoticeLayout,
  MIRROR_CONTROL_COLLAPSE_MS,
  type MirrorNoticeBar,
} from "./mirrorNoticeLayout";

export type MirrorUpdateKind = "action" | "pending" | "control" | "slow";

export function useMirrorUpdate(input: {
  readonly action: string | null;
  readonly pending: string | null;
  /** Why the live picture has no control. */
  readonly control: string | null;
  readonly slow: boolean;
  readonly hidden: boolean;
  readonly isRouteActive: () => boolean;
}) {
  const { action, pending, control, hidden, isRouteActive } = input;
  const slow = input.slow ? mirrorStatusCopy.slowLink() : null;
  const text = action ?? pending ?? control ?? slow;
  // Which line wins is decided once here, so the stage can tie a settled chip
  // to the control notice itself rather than to whatever text is showing.
  const kind: MirrorUpdateKind | null =
    action !== null
      ? "action"
      : pending !== null
        ? "pending"
        : control !== null
          ? "control"
          : slow !== null
            ? "slow"
            : null;
  // Keep an interrupted condition spoken until it actually clears, even if a
  // higher-priority message or a menu temporarily replaces it.
  const spoken = useRef(new Set<string>());
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- announce the visible update through the native screen reader
  useEffect(() => {
    for (const line of spoken.current) {
      if (line !== action && line !== pending && line !== control && line !== slow)
        spoken.current.delete(line);
    }
    if (
      hidden ||
      !text ||
      spoken.current.has(text) ||
      !isRouteActive() ||
      AppState.currentState !== "active"
    )
      return;
    spoken.current.add(text);
    AccessibilityInfo.announceForAccessibility(text);
  }, [action, pending, control, slow, text, hidden, isRouteActive]);
  return text === null || kind === null ? null : { text, slow: kind === "slow", kind };
}

/** The compact banner and its settled chip, kept inside the stream's top third. */
function ControlNotice(props: {
  readonly text: string;
  readonly chip: string;
  readonly hidden: boolean;
  readonly picture: MirrorRect;
  readonly padding: MirrorPanelPadding;
  readonly safeTop: number;
  readonly bar: MirrorNoticeBar | null;
}) {
  const [settledFor, setSettledFor] = useState<string | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the control notice settles into its chip on a timer
  useEffect(() => {
    if (props.hidden) return;
    const timer = setTimeout(() => setSettledFor(props.text), MIRROR_CONTROL_COLLAPSE_MS);
    return () => clearTimeout(timer);
  }, [props.hidden, props.text]);
  const layout = deriveMirrorNoticeLayout({
    picture: props.picture,
    padding: props.padding,
    safeTop: props.safeTop,
    bar: props.bar,
  });
  const settled = settledFor === props.text;
  const rect = settled ? layout.chip : layout.banner;
  return (
    <View
      testID={settled ? "mirror-notice-chip" : "mirror-notice"}
      pointerEvents="none"
      accessibilityElementsHidden={props.hidden}
      importantForAccessibility={props.hidden ? "no-hide-descendants" : "auto"}
      style={{
        position: "absolute",
        left: rect.x,
        top: rect.y,
        width: rect.width,
        height: rect.height,
        opacity: props.hidden ? 0 : 1,
      }}
      className={
        settled
          ? "flex-row items-center justify-center"
          : "items-center justify-start overflow-hidden"
      }
    >
      <View
        className={
          settled
            ? "max-w-full flex-row items-center gap-1.5 rounded-full border border-white/15 bg-black/85 px-2.5 py-1"
            : "max-w-[360px] rounded-2xl border border-white/15 bg-black/85 px-3 py-1.5"
        }
      >
        <AppText
          accessibilityLabel={props.text}
          numberOfLines={settled ? 1 : 2}
          className={
            settled
              ? "text-xs font-t3-medium text-[#F5F5F5]"
              : "text-center text-sm font-t3-medium text-[#F5F5F5]"
          }
        >
          {settled ? props.chip : props.text}
        </AppText>
      </View>
    </View>
  );
}

export function MirrorUpdate(props: {
  readonly update: {
    readonly text: string;
    readonly slow: boolean;
    readonly kind: MirrorUpdateKind;
  };
  readonly hidden: boolean;
  readonly picture: MirrorRect;
  readonly padding: MirrorPanelPadding;
  readonly zoom: MirrorRect | null;
  readonly bottom: number;
  readonly fontScale: number;
  /** Short label for the settled chip; null keeps the notice a full banner. */
  readonly chip?: string | null;
  readonly safeTop?: number;
  readonly bar?: MirrorNoticeBar | null;
}) {
  const { picture, padding, zoom, hidden, update } = props;
  if (props.chip != null && update.kind === "control") {
    return (
      <ControlNotice
        key={update.text}
        text={update.text}
        chip={props.chip}
        hidden={hidden}
        picture={picture}
        padding={padding}
        safeTop={props.safeTop ?? 0}
        bar={props.bar ?? null}
      />
    );
  }
  const top = picture.y + padding.top;
  const bottom = Math.min(props.bottom, picture.y + picture.height - padding.bottom);
  const zoomAtTop = zoom !== null && zoom.y < top + 24;
  const start = zoomAtTop ? zoom.y + zoom.height : top;
  const end = zoom && !zoomAtTop ? Math.min(bottom, zoom.y) : bottom;
  const inset = end - start >= 64 ? 12 : 0;
  const room = end - start - inset * 2;
  const compact = room < 20 * props.fontScale + 18;
  const lines = Math.floor((room - (compact ? 2 : 18)) / (20 * props.fontScale));
  return (
    <View
      testID={update.slow ? "mirror-slow-link" : "mirror-notice"}
      pointerEvents="none"
      accessibilityElementsHidden={hidden}
      importantForAccessibility={hidden ? "no-hide-descendants" : "auto"}
      style={{
        position: "absolute",
        left: picture.x + padding.left + 12,
        top: start + inset,
        width: Math.max(0, picture.width - padding.left - padding.right - 24),
        height: Math.max(0, room),
        opacity: hidden ? 0 : 1,
      }}
      className="items-center justify-end overflow-hidden"
    >
      <View
        className={`max-w-full rounded-2xl border border-white/15 bg-black/85 px-3 ${compact ? "py-0" : "py-2"}`}
      >
        <AppText
          accessibilityLabel={update.text}
          numberOfLines={Math.max(1, Math.min(4, lines))}
          adjustsFontSizeToFit={lines < 1}
          className="max-w-[360px] text-center text-sm font-t3-medium text-[#F5F5F5]"
        >
          {update.text}
        </AppText>
      </View>
    </View>
  );
}
