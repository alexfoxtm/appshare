/**
 * The Mirror menu as native rows: Toolbar.Menu on the Duo rail, T3's Menu on
 * the top bar. Quality and Spaces nest; the system owns the glass morph.
 */

import type { MenuAction } from "@react-native-menu/menu";
import { useGT, useMessages } from "gt-react-native";
import type { ReactNode } from "react";

import type {
  HostSettings,
  MirrorAudio,
  MirrorAudioFeature,
  MirrorInputMode,
  QualityField,
  Spaces,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { DuoRailMenuAction } from "../../components/ui/DuoRail";
import { Menu } from "../../components/ui/Menu";
import { useFormattingLocale } from "../../i18n/formattingLocale";
import {
  MIRROR_MAX_STREAM_LONG_EDGE_CHOICES,
  type MirrorMaxStreamLongEdge,
} from "../../lib/mirrorFrameRate";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import type { CropEdge } from "./mirrorCropGeometry.ts";
import {
  captureScaleName,
  maxFPSName,
  mbps,
  qualityFieldChoices,
  qualityFieldCurrentReason,
  qualityFieldPending,
  qualityFieldSelection,
  qualityFieldValue,
  qualityName,
  qualityPresets,
  qualitySelection,
  qualitySummary,
} from "./mirrorQuality.ts";
import {
  canOfferSpaces,
  captureSpace,
  isSpaceOwnership,
  requestSpace,
  showsStaleNote,
  spaceNumber,
  validSpaces,
  type MirrorSpaceAdmission,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";

export type MirrorMenuProps = {
  readonly input?: {
    readonly mode: MirrorInputMode;
    readonly enabled: boolean;
    readonly onChange: (mode: MirrorInputMode) => void;
  };
  readonly scaling: {
    readonly mode: "fit" | "fill";
    /** The settled magnification, for the level shown beside the choices. */
    readonly scale: number;
    readonly fitLabel: string;
    readonly fillDisabled: boolean;
    readonly enabled: boolean;
    readonly onSelect: (mode: "fit" | "fill") => void;
    readonly onReset?: (() => void) | undefined;
    /** What a Fill crops and how to reach the rest, from the live viewport. */
    readonly crop?: {
      readonly scale: number;
      readonly edges: readonly CropEdge[];
      /** A one-finger drag pans here: iOS Direct Touch only. */
      readonly dragPans: boolean;
    } | null;
  };
  readonly quality?: {
    readonly settings: HostSettings | null;
    readonly busy: boolean;
    readonly disabled: boolean;
    readonly note: string | null;
    readonly onChange: (bitrate: number | null) => void;
    /** Per-field host rows for frame rate and capture scale. */
    readonly fields?: boolean;
    readonly changeField?: (field: QualityField, value: number | null) => void;
    readonly remembered?: MirrorQualityMemory;
    /** Screen shares also have device-only preferences on the root menu. */
    readonly screenShare?: boolean;
    /** The device frame-rate row belongs to screen shares only. */
    readonly frameRateField?: boolean;
  } | null;
  readonly gatherOnMatch?: {
    readonly value: boolean;
    readonly onChange: (enabled: boolean) => void;
  } | null;
  /** The "Show keyboard automatically" setting: the Mac's text focus opens the keyboard. */
  readonly keyboardAutomatically?: {
    readonly value: boolean;
    readonly onChange: (enabled: boolean) => void;
  } | null;
  readonly resolution?:
    | {
        readonly value: MirrorMaxStreamLongEdge;
        readonly onChange: (value: MirrorMaxStreamLongEdge) => void;
      }
    | undefined;
  readonly frameRate?: {
    readonly value: "auto" | 30 | 60 | 120;
    readonly disabled: boolean;
    readonly onChange: (value: "auto" | 30 | 60 | 120) => void;
  } | null;
  readonly audio?: {
    readonly state: MirrorAudio;
    readonly onChange: (feature: MirrorAudioFeature, enabled: boolean) => void;
  };
  /** Opens the send-files run; absent where the build or the Mac cannot send. */
  readonly sendFiles?: { readonly onPress: () => void } | null;
  readonly keys?: {
    readonly open: boolean;
    readonly available: boolean;
    readonly onToggle: () => void;
  } | null;
  /** The native still over the picture; absent where the platform has none. */
  readonly selectText?: {
    readonly enabled: boolean;
    readonly onSelect: () => void;
  } | null;
  readonly spaces?: {
    readonly spaces: Spaces | undefined;
    readonly canSelect: boolean | undefined;
    readonly ownership: string | undefined;
    readonly onSelect:
      | ((request: MirrorSpaceRequest) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>)
      | undefined;
    readonly switching?: string;
    /** The Mac's desktops changed under the request: say so. */
    readonly onStale: () => void;
  } | null;
  readonly split?: { readonly value: boolean; readonly onChange: (value: boolean) => void } | null;
  /** Hides the chrome for a clean picture; the reveal handle is the way back. */
  readonly hideControls?: { readonly onPress: () => void } | null;
  readonly help?: (() => void) | null;
  /** One Mac window is shared: input is fixed to Direct Touch. */
  readonly windowShare?: boolean;
};

const sf = (name: string) => name;

function menuIcon(action: DuoRailMenuAction): string | undefined {
  return typeof action.icon === "string" ? action.icon : undefined;
}

/** One rail action as a MenuView row, keeping submenus nested. */
function toMenuAction(action: DuoRailMenuAction): MenuAction {
  const icon = menuIcon(action);
  const row: MenuAction = {
    id: action.key,
    title: action.label,
    ...(action.description === undefined ? {} : { subtitle: action.description }),
    ...(icon === undefined ? {} : { image: icon }),
  };
  if (action.actions !== undefined) {
    return {
      ...row,
      ...(action.inline === true ? { displayInline: true } : {}),
      subactions: action.actions.map(toMenuAction),
    };
  }
  return {
    ...row,
    ...(action.checked === undefined
      ? {}
      : { state: action.checked ? ("on" as const) : ("off" as const) }),
    ...(action.disabled === true
      ? { attributes: { disabled: true as const } }
      : action.destructive === true
        ? { attributes: { destructive: true as const } }
        : {}),
  };
}

function byKey(
  actions: ReadonlyArray<DuoRailMenuAction>,
  key: string,
): DuoRailMenuAction | undefined {
  for (const action of actions) {
    if (action.key === key) return action;
    const nested = action.actions === undefined ? undefined : byKey(action.actions, key);
    if (nested !== undefined) return nested;
  }
  return undefined;
}

/**
 * The top bar's ⋯: T3's native Menu anchored to the control that draws it.
 * The Duo rail uses the same action rows through Toolbar.Menu instead.
 */
export function MirrorMenu(props: {
  readonly actions: ReadonlyArray<DuoRailMenuAction>;
  /** Reports the native menu's presentation so the trigger can say expanded. */
  readonly onOpenChange?: (open: boolean) => void;
  readonly children: ReactNode;
}) {
  const gt = useGT();
  return (
    <Menu
      accessibilityLabel={gt`More options`}
      accessibilityRole="button"
      accessible
      actions={props.actions.map(toMenuAction)}
      onOpenMenu={() => props.onOpenChange?.(true)}
      onCloseMenu={() => props.onOpenChange?.(false)}
      onPressAction={({ nativeEvent }) => {
        byKey(props.actions, nativeEvent.event)?.onPress?.();
      }}
    >
      {props.children}
    </Menu>
  );
}

/**
 * Every row the Mirror menu offers, in one tree. Root rows first; Quality and
 * Spaces carry their own rows. An entry point exists only when its submenu has
 * something to show.
 */
export function useMirrorMenuActions(props: MirrorMenuProps): DuoRailMenuAction[] {
  const gt = useGT();
  const resolve = useMessages();
  const locale = useFormattingLocale();
  const actions: DuoRailMenuAction[] = [];

  if (props.windowShare) {
    actions.push({
      key: "window-note",
      label: gt`Direct Touch only`,
      disabled: true,
    });
  }

  const spacesOffer = validSpaces(props.spaces?.spaces);
  const spacesOwnership = props.spaces?.ownership;
  const spacesSelect = props.spaces?.onSelect;
  if (
    props.spaces !== null &&
    props.spaces !== undefined &&
    spacesOffer !== null &&
    isSpaceOwnership(spacesOwnership) &&
    spacesSelect !== undefined &&
    (canOfferSpaces(spacesOffer, props.spaces.canSelect) ||
      (props.spaces.switching !== undefined && spacesOffer.ids.includes(props.spaces.switching)))
  ) {
    const switching =
      props.spaces.switching !== undefined && spacesOffer.ids.includes(props.spaces.switching)
        ? props.spaces.switching
        : null;
    const onStale = props.spaces.onStale;
    actions.push({
      key: "spaces",
      label: gt`Spaces`,
      description: `${spacesOffer.ids.indexOf(spacesOffer.current) + 1} / ${spacesOffer.ids.length}`,
      icon: sf("square.grid.2x2"),
      actions: spacesOffer.ids.map((id) => {
        const current = id === spacesOffer.current;
        const number = spaceNumber(spacesOffer, id);
        const label =
          number === null
            ? gt`Desktop`
            : current
              ? gt`Space ${number}, current`
              : gt`Space ${number}`;
        return {
          key: `spaces:${id}`,
          label,
          checked: current,
          disabled: current || switching !== null,
          onPress: () => {
            if (switching !== null) return;
            const captured = captureSpace(spacesOffer, id, spacesOwnership);
            if (captured === null) return;
            let admission: MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
            try {
              admission = spacesSelect(requestSpace(captured));
            } catch {
              return;
            }
            void Promise.resolve(admission).then(
              (answer) => {
                if (showsStaleNote(answer)) onStale();
              },
              () => {},
            );
          },
        };
      }),
    });
  }

  if (props.keys?.available) {
    const keys = props.keys;
    actions.push({
      key: "keys",
      label: gt`Keys`,
      description: keys.open ? gt`On` : gt`Off`,
      icon: sf("keyboard"),
      checked: keys.open,
      onPress: keys.onToggle,
    });
  }
  if (props.selectText) {
    const selectText = props.selectText;
    actions.push({
      key: "select-text",
      label: gt`Select text`,
      icon: sf("doc.text"),
      disabled: !selectText.enabled,
      onPress: selectText.onSelect,
    });
  }
  if (props.help) {
    const help = props.help;
    actions.push({
      key: "help",
      label: gt`Gestures & help`,
      icon: sf("questionmark.bubble"),
      onPress: help,
    });
  }

  if (props.input) {
    const input = props.input;
    actions.push({
      key: "input",
      label: gt`Input`,
      icon: sf("hand.point.up.left"),
      actions: [
        {
          key: "input:directTouch",
          label: gt`Direct Touch`,
          checked: input.mode === "directTouch",
          disabled: !input.enabled,
          onPress: () => input.onChange("directTouch"),
        },
        {
          key: "input:touchpad",
          label: gt`Trackpad`,
          checked: input.mode === "touchpad",
          disabled: !input.enabled,
          onPress: () => input.onChange("touchpad"),
        },
      ],
    });
  }

  if (props.audio) {
    const audio = props.audio;
    for (const feature of ["sound", "mic"] as const) {
      const status = audio.state[feature];
      // A row that cannot act is not drawn at all: no greyed dead end.
      if (status === "unavailable") continue;
      const active = status === "on" || status === "pending";
      actions.push({
        key: `audio:${feature}`,
        label: feature === "sound" ? gt`Mac audio` : gt`Use this device's mic on the Mac`,
        description:
          status === "pending"
            ? gt`Cancel request`
            : status === "denied"
              ? gt`Try again`
              : active
                ? gt`On`
                : gt`Off`,
        icon: sf(feature === "sound" ? "speaker.wave.2" : "mic"),
        checked: status === "on",
        onPress: () => audio.onChange(feature, !active),
      });
    }
  }

  if (props.sendFiles) {
    const sendFiles = props.sendFiles;
    actions.push({
      key: "send-files",
      label: gt`Send File to Mac…`,
      icon: sf("square.and.arrow.up"),
      onPress: sendFiles.onPress,
    });
  }

  if (props.gatherOnMatch) {
    const gather = props.gatherOnMatch;
    actions.push({
      key: "gather",
      label: gt`Gather windows on Match`,
      icon: sf("macwindow"),
      checked: gather.value,
      onPress: () => gather.onChange(!gather.value),
    });
  }

  if (props.keyboardAutomatically) {
    const keyboard = props.keyboardAutomatically;
    actions.push({
      key: "keyboard-automatically",
      label: gt`Show keyboard automatically`,
      icon: sf("keyboard"),
      checked: keyboard.value,
      onPress: () => keyboard.onChange(!keyboard.value),
    });
  }

  const scale = props.scaling.scale;
  const scaleText = new Intl.NumberFormat(locale, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 2,
  }).format(scale);
  const crop = props.scaling.crop ?? null;
  const cropEdges =
    crop === null
      ? ""
      : crop.edges.length === 1
        ? `${crop.edges[0]} edge`
        : `${crop.edges.slice(0, -1).join(", ")} and ${crop.edges[crop.edges.length - 1]} edges`;
  const cropText =
    crop === null
      ? ""
      : new Intl.NumberFormat(locale, {
          minimumFractionDigits: 1,
          maximumFractionDigits: 2,
        }).format(crop.scale);
  const cropNote =
    crop === null
      ? null
      : crop.dragPans
        ? gt`Cropped ${cropText}× · ${cropEdges} hidden. Drag to pan.`
        : gt`Cropped ${cropText}× · ${cropEdges} hidden.`;
  const zoomNote = !props.scaling.enabled
    ? gt`Unavailable`
    : props.scaling.mode === "fill" && cropNote
      ? cropNote
      : scale >= 1.05
        ? `${scaleText}×`
        : null;
  actions.push({
    key: "scaling",
    label: gt`Scaling`,
    description: zoomNote ?? undefined,
    icon: sf("arrow.up.left.and.arrow.down.right"),
    actions: [
      {
        key: "scaling:fit",
        label: props.scaling.fitLabel,
        checked: props.scaling.mode === "fit",
        disabled: !props.scaling.enabled,
        // A press on the current base keeps a manual zoom; only a change runs.
        onPress: () => {
          if (props.scaling.mode !== "fit") props.scaling.onSelect("fit");
        },
      },
      {
        key: "scaling:fill",
        label: gt`Fill screen`,
        checked: props.scaling.mode === "fill",
        disabled: !props.scaling.enabled || props.scaling.fillDisabled,
        onPress: () => {
          if (props.scaling.mode !== "fill") props.scaling.onSelect("fill");
        },
      },
      ...(props.scaling.onReset
        ? [
            {
              key: "scaling:reset",
              label: gt`Reset zoom`,
              icon: sf("minus"),
              onPress: props.scaling.onReset,
            },
          ]
        : []),
      ...(zoomNote === null ? [] : [{ key: "scaling:note", label: zoomNote, disabled: true }]),
    ],
  });

  if (props.split) {
    const split = props.split;
    actions.push({
      key: "split",
      label: gt`Split at fold`,
      description: split.value ? gt`On` : gt`Off`,
      icon: sf("square.split.2x1"),
      checked: split.value,
      onPress: () => split.onChange(!split.value),
    });
  }

  // One Quality page owns every stream setting: the Mac's preset and caps,
  // then this device's frame-rate and resolution caps. No duplicate root rows.
  const quality = props.quality;
  const streamRows = [
    ...(quality === null || quality === undefined ? [] : qualityRows(quality, gt, resolve)),
    ...deviceFrameRateRows(props.frameRate ?? null, gt),
    ...deviceResolutionRows(props.resolution, gt),
  ];
  // The note explains the page, so it never creates one by itself.
  const qualityActions: DuoRailMenuAction[] =
    streamRows.length === 0
      ? []
      : [...streamRows, { key: "quality:hint", label: gt`Mac-wide setting`, disabled: true }];
  if (qualityActions.length > 0) {
    const summary = quality?.settings ? qualitySummary(quality.settings, resolve) : null;
    actions.push({
      key: "quality",
      label: gt`Quality`,
      description: summary?.current,
      icon: sf("slider.horizontal.3"),
      actions: qualityActions,
    });
  }

  // Last: leaving the menu for a clean picture is the one row that changes
  // the chrome itself, and its handle returns it.
  if (props.hideControls) {
    const hideControls = props.hideControls;
    actions.push({
      key: "hide-controls",
      label: gt`Hide controls`,
      icon: sf("eye.slash"),
      onPress: hideControls.onPress,
    });
  }

  return actions;
}

type MenuQuality = NonNullable<MirrorMenuProps["quality"]>;

function qualityRows(
  quality: MenuQuality,
  gt: ReturnType<typeof useGT>,
  resolve: ReturnType<typeof useMessages>,
): DuoRailMenuAction[] {
  const settings = quality.settings;
  if (settings === null || !settings.supported) return [];
  const summary = qualitySummary(settings, resolve);
  const presets = qualityPresets(settings);
  const selection = qualitySelection(settings);
  const pending = settings.pendingBitrate;
  const waitingAny =
    pending !== null || settings.pendingMaxFPS !== null || settings.pendingCaptureScale !== null;
  const locked = quality.busy || quality.disabled || waitingAny;
  const rows: DuoRailMenuAction[] = [
    {
      key: "quality:auto",
      label: gt`Auto`,
      description: summary?.current,
      checked: selection === "auto",
      disabled: locked,
      onPress: () => quality.onChange(null),
    },
    ...presets.map((bitrate) => ({
      key: `quality:${bitrate}`,
      label: gt`${qualityName(bitrate, resolve)}, ${mbps(bitrate)} Mbps`,
      checked: selection === bitrate,
      disabled: locked,
      onPress: () => quality.onChange(bitrate),
    })),
  ];
  const changeField = quality.changeField;
  if (quality.fields === true && changeField !== undefined) {
    for (const field of ["maxFPS", "captureScale"] as const) {
      if (field === "maxFPS" && quality.frameRateField === false) continue;
      const choices = qualityFieldChoices(settings, field);
      const current = qualityFieldValue(settings, field);
      const offered = qualityFieldSelection(settings, field, quality.remembered?.[field]);
      const selected = offered !== "auto" && !choices.includes(offered) ? "auto" : offered;
      const waiting = qualityFieldPending(settings, field);
      const name = (value: number) =>
        field === "maxFPS" ? maxFPSName(value) : captureScaleName(value, resolve);
      // The Mac's cap is one Mac-wide setting: the submenu says so in two
      // words instead of a sentence, and Auto carries the running value.
      // Name the scope, not just the unit: a screen share can draw the Mac's
      // cap and this device's cap on the same page.
      const title = field === "maxFPS" ? gt`Mac frame rate` : gt`Mac resolution`;
      const currentName = current === null ? null : name(current);
      const currentReason = qualityFieldCurrentReason(settings, field, resolve);
      rows.push({
        key: `quality:${field}`,
        label: title,
        icon: sf(field === "maxFPS" ? "timer" : "rectangle.expand.vertical"),
        actions: [
          {
            key: `quality:${field}:auto`,
            label: gt`Auto`,
            description: currentName ?? undefined,
            checked: selected === "auto",
            disabled: locked,
            onPress: () => changeField(field, null),
          },
          ...choices.map((value) => ({
            key: `quality:${field}:${value}`,
            label: name(value),
            checked: selected === value,
            disabled: locked,
            onPress: () => changeField(field, value),
          })),
          ...(currentName !== null && currentReason !== null
            ? [
                {
                  key: `quality:${field}:current`,
                  label: gt`${currentName}, not offered`,
                  description: currentReason ?? undefined,
                  disabled: true,
                },
              ]
            : []),
          ...(waiting === null
            ? []
            : [{ key: `quality:${field}:waiting`, label: gt`Waiting…`, disabled: true }]),
        ],
      });
    }
  }
  if (summary?.away) rows.push({ key: "quality:away", label: summary.away, disabled: true });
  if (summary?.running)
    rows.push({ key: "quality:running", label: gt`Running: ${summary.running}`, disabled: true });
  if (quality.note !== null)
    rows.push({ key: "quality:note", label: quality.note, disabled: true });
  return rows;
}

/** This device's frame-rate cap, on the Quality page with the Mac's own cap. */
function deviceFrameRateRows(
  frameRate: MirrorMenuProps["frameRate"],
  gt: ReturnType<typeof useGT>,
): DuoRailMenuAction[] {
  if (!frameRate || frameRate.disabled) return [];
  const choices = ["auto", 30, 60, 120] as const;
  const name = (value: (typeof choices)[number]) => (value === "auto" ? gt`Auto` : `${value} fps`);
  return [
    {
      key: "quality:deviceFPS",
      label: gt`Device frame rate`,
      description: frameRate.value === "auto" ? gt`Auto` : `${frameRate.value} fps`,
      icon: sf("timer"),
      actions: choices.map((value) => ({
        key: `quality:deviceFPS:${value}`,
        label: name(value),
        checked: frameRate.value === value,
        onPress: () => frameRate.onChange(value),
      })),
    },
  ];
}

/** This device's resolution cap, on the same Quality page. */
function deviceResolutionRows(
  resolution: MirrorMenuProps["resolution"],
  gt: ReturnType<typeof useGT>,
): DuoRailMenuAction[] {
  if (!resolution) return [];
  const name = (value: number) =>
    value === 0 ? gt`Auto` : value === 3840 ? "4K" : `${(value * 9) / 16}p`;
  return [
    {
      key: "quality:deviceResolution",
      label: gt`Device resolution`,
      description: name(resolution.value),
      icon: sf("desktopcomputer"),
      actions: MIRROR_MAX_STREAM_LONG_EDGE_CHOICES.map((value) => ({
        key: `quality:deviceResolution:${value}`,
        label: name(value),
        checked: resolution.value === value,
        onPress: () => resolution.onChange(value),
      })),
    },
  ];
}
