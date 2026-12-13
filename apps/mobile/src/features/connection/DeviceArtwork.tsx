import { memo, useId } from "react";
import { View, type StyleProp, type ViewStyle } from "react-native";
import Svg, { Defs, LinearGradient, Path, Rect, Stop } from "react-native-svg";

export const DeviceArtwork = memo(function DeviceArtwork(props: {
  readonly style?: StyleProp<ViewStyle>;
}) {
  const prefix = useId().replaceAll(":", "");
  const paint = (id: string) => `url(#${prefix}-${id})`;
  return (
    <View pointerEvents="none" accessible={false} style={props.style}>
      <Svg width="100%" height="100%" viewBox="0 0 300 200" preserveAspectRatio="xMidYMid slice">
        <Defs>
          <LinearGradient id={`${prefix}-sky`} x1="0%" y1="0%" x2="87%" y2="90%">
            <Stop offset="0%" stopColor="#A72461" />
            <Stop offset="23%" stopColor="#D34273" />
            <Stop offset="55%" stopColor="#EC6565" />
            <Stop offset="100%" stopColor="#8B0025" />
          </LinearGradient>
          <LinearGradient id={`${prefix}-sunlit`} x1="12%" y1="54%" x2="100%" y2="0%">
            <Stop offset="0%" stopColor="#D35755" />
            <Stop offset="44%" stopColor="#F6A082" />
            <Stop offset="74%" stopColor="#F99054" />
            <Stop offset="100%" stopColor="#E34820" />
          </LinearGradient>
          <LinearGradient id={`${prefix}-ribbon`} x1="5%" y1="5%" x2="82%" y2="67%">
            <Stop offset="0%" stopColor="#680538" />
            <Stop offset="37%" stopColor="#B80036" />
            <Stop offset="63%" stopColor="#FD3030" />
            <Stop offset="86%" stopColor="#D9140B" />
            <Stop offset="100%" stopColor="#550505" />
          </LinearGradient>
          <LinearGradient id={`${prefix}-shade`} x1="16%" y1="46%" x2="92%" y2="70%">
            <Stop offset="0" stopColor="#560529" />
            <Stop offset="0.42" stopColor="#BE293A" />
            <Stop offset="0.66" stopColor="#ED735B" />
            <Stop offset="0.83" stopColor="#8E1D13" />
            <Stop offset="1" stopColor="#310101" />
          </LinearGradient>
          <LinearGradient id={`${prefix}-front`} x1="0%" y1="0%" x2="90%" y2="70%">
            <Stop offset="0" stopColor="#B12660" />
            <Stop offset="0.46" stopColor="#52021E" />
            <Stop offset="1" stopColor="#270006" />
          </LinearGradient>
        </Defs>
        <Rect width="300" height="200" fill="#000000" />
        <Path
          d="M0 10C52 25 88 97 143 110C185 121 217 60 270 59Q286 59 300 69V200H0Z"
          fill={paint("sky")}
        />
        <Path
          d="M108 117C143 97 179 93 212 79C261 58 275 49 300 69L300 145L154 150Z"
          fill={paint("sunlit")}
        />
        <Path
          d="M0 10C54 27 98 111 157 117C204 124 242 30 300 69"
          fill="none"
          stroke="#FFD9CB"
          strokeOpacity={0.7}
          strokeWidth={0.8}
        />
        <Path
          d="M0 54C68 72 90 149 155 137C212 126 233 47 286 85L300 97V200H0Z"
          fill={paint("ribbon")}
        />
        <Path
          d="M0 54C68 72 90 149 155 137C212 126 233 47 286 85L300 97"
          fill="none"
          stroke="#FFAA9D"
          strokeOpacity={0.68}
          strokeWidth={1.2}
        />
        <Path
          d="M0 103C65 124 105 175 167 158C207 147 215 111 237 98C274 76 290 104 300 127V200H0Z"
          fill={paint("shade")}
        />
        <Path
          d="M0 132C81 144 120 201 177 174C217 155 216 106 249 100C273 96 289 108 300 132V200H0Z"
          fill={paint("front")}
        />
        <Path
          d="M0 132C81 144 120 201 177 174C217 155 216 106 249 100C273 96 289 108 300 132"
          fill="none"
          stroke="#FFD3B4"
          strokeWidth={1.6}
          strokeOpacity={0.7}
        />
      </Svg>
    </View>
  );
});
