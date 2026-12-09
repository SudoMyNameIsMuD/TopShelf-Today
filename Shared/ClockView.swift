import SwiftUI

// Adapted from the owner's SudoMyNameIsMuD/KidsClock ClockFaceView and ClockTime.
struct ClockTime {
  let hourAngle: Double
  let minuteAngle: Double
  let secondAngle: Double

  init(date: Date, calendar: Calendar = .autoupdatingCurrent) {
    let hour = Double(calendar.component(.hour, from: date))
    let minute = Double(calendar.component(.minute, from: date))
    let wholeSecond = Double(calendar.component(.second, from: date))
    let second = wholeSecond + Double(calendar.component(.nanosecond, from: date)) / 1_000_000_000
    hourAngle = (hour.truncatingRemainder(dividingBy: 12) + minute / 60 + second / 3600) * 30
    minuteAngle = (minute + second / 60) * 6
    secondAngle = wholeSecond * 6
  }
}

struct ClockView: View {
  let date: Date
  let style: ClockStyle
  var showsSeconds = true

  var body: some View {
    Group {
      if style == .digital {
        Text(date, format: .dateTime.hour().minute())
          .font(.system(size: 110, weight: .medium, design: .rounded))
          .monospacedDigit()
          .minimumScaleFactor(0.35)
          .lineLimit(1)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        analog
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(style.title)
    .accessibilityValue(date.formatted(date: .omitted, time: .standard))
  }

  private let hourColors: [Color] = [
    .red, .orange, .orange, .yellow, .green, .green,
    .teal, .blue, .blue, .purple, .purple, .pink,
  ]

  private var analog: some View {
    GeometryReader { geometry in
      let size = min(geometry.size.width, geometry.size.height)
      let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
      let time = ClockTime(date: date)
      let colorful = style == .kids
      ZStack {
        Circle()
          .fill(Color(red: 0.14, green: 0.15, blue: 0.19))
          .overlay {
            Circle().strokeBorder(
              colorful ? Color(red: 0.65, green: 0.39, blue: 0.19) : .white.opacity(0.35),
              lineWidth: size * (colorful ? 0.025 : 0.008))
          }
          .frame(width: size, height: size)
          .position(center)

        ForEach(0..<60, id: \.self) { minute in
          Path { path in
            path.move(
              to: point(
                at: Double(minute) * 6,
                radius: size * (minute.isMultiple(of: 5) ? 0.402 : 0.414), center: center))
            path.addLine(to: point(at: Double(minute) * 6, radius: size * 0.429, center: center))
          }
          .stroke(.white, lineWidth: size * (minute.isMultiple(of: 5) ? 0.004 : 0.002))

          if colorful {
            Text("\(minute)")
              .font(.system(size: size * (minute.isMultiple(of: 5) ? 0.025 : 0.021), weight: .bold))
              .foregroundStyle(.white)
              .frame(width: size * 0.045, height: size * 0.045)
              .background {
                if minute.isMultiple(of: 5) { Circle().fill(hourColors[minute / 5]) }
              }
              .position(point(at: Double(minute) * 6, radius: size * 0.455, center: center))
          }
        }

        ForEach(0..<12, id: \.self) { index in
          Text("\(index == 0 ? 12 : index)")
            .font(.system(size: size * 0.085, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size * 0.115, height: size * 0.115)
            .background {
              if colorful { Circle().fill(hourColors[index]) }
            }
            .position(point(at: Double(index) * 30, radius: size * 0.32, center: center))
        }

        hand(
          angle: time.hourAngle, length: size * 0.25, width: size * 0.035,
          color: colorful ? .red : .white, center: center)
        hand(
          angle: time.minuteAngle, length: size * 0.38, width: size * 0.025,
          color: colorful ? .blue : .white, center: center)
        if showsSeconds {
          hand(
            angle: time.secondAngle, length: size * 0.4, width: size * 0.008,
            color: colorful ? .green : .orange, center: center)
        }
        Circle().fill(colorful ? Color(red: 0.14, green: 0.15, blue: 0.19) : .white)
          .overlay { Circle().strokeBorder(.blue, lineWidth: size * 0.008) }
          .frame(width: size * 0.045, height: size * 0.045)
          .position(center)
      }
    }
  }

  private func point(at angle: Double, radius: CGFloat, center: CGPoint) -> CGPoint {
    let radians = angle * .pi / 180
    return CGPoint(x: center.x + radius * sin(radians), y: center.y - radius * cos(radians))
  }

  private func hand(angle: Double, length: CGFloat, width: CGFloat, color: Color, center: CGPoint)
    -> some View
  {
    Path { path in
      path.move(to: center)
      path.addLine(to: point(at: angle, radius: length, center: center))
    }.stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
  }
}

extension Color {
  init(calendarHex: String) {
    let text = calendarHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let rgb = UInt64(text.prefix(6), radix: 16) ?? 0x5AC8FA
    self.init(
      .sRGB, red: Double((rgb >> 16) & 255) / 255,
      green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
  }
}

func temperatureText(_ celsius: Double, fahrenheit: Bool) -> String {
  let value = fahrenheit ? celsius * 9 / 5 + 32 : celsius
  return "\(Int(value.rounded()))°\(fahrenheit ? "F" : "C")"
}
