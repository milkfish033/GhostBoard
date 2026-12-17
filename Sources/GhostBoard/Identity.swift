import SwiftUI

struct Ink {
    let dark: Bool
    var paper: Color { dark ? Color(red: 0.026, green: 0.036, blue: 0.032) : .white }
    var text: Color { dark ? Color(white: 0.96) : Color(white: 0.045) }
    var dim: Color { dark ? Color(white: 0.67) : Color(white: 0.39) }
    var rule: Color { text.opacity(dark ? 0.16 : 0.13) }
    var signal: Color { dark ? Color(red: 0.32, green: 0.98, blue: 0.56) : .black }
}

struct Fish: View {
    let dark: Bool
    // Whole cells stay sharp in both the window and Dock icon.
    private static let sprite = [
        "...................###......",
        "..................#++#......",
        ".................#+++#......",
        "...............##++++##.....",
        ".............###########....",
        "...........##WW##WWWWWW##...",
        ".......#..#WW##WW######W##..",
        ".......###WW##WW##WWWWWW##..",
        "....##.#++###WW##WWWWWWWW##.",
        ".......#++###WW#WW#WWWW#WW#.",
        "..##....#++##WW#WWWWWWWWWW#.",
        ".....#.#++###WW#WWW#WW#WWW#.",
        "##.....#++#W##W##WWW##WWW##.",
        "....##.###WW#++##WWWWWWW##..",
        ".......#..####++#########...",
        ".............#######........",
        "..............#+++#.........",
        "...............###.........."
    ]
    var body: some View {
        Canvas { context, size in
            let pitch = min(size.width / 28, size.height / 18)
            for (y, row) in Self.sprite.enumerated() {
                for (x, ch) in row.enumerated() where ch != "." {
                    let color: Color
                    switch ch {
                    case "W": color = .white
                    case "+": color = dark ? Ink(dark: true).signal : .white
                    default: color = dark && x < 7 ? Ink(dark: true).signal : .black
                    }
                    let rect = CGRect(x: CGFloat(x) * pitch, y: CGFloat(y) * pitch, width: pitch, height: pitch)
                    context.fill(Path(rect), with: .color(color), style: FillStyle(antialiased: false))
                }
            }
        }.aspectRatio(28/18, contentMode: .fit).accessibilityHidden(true)
    }
}

struct Glyph: View {
    let id: String
    var body: some View {
        let styles = [
            [4,10,17,10,4], [14,17,21,17,14], [17,10,4,10,17], [1,2,4,8,16],
            [4,14,27,14,4], [14,4,31,4,14], [27,10,0,10,27], [21,0,21,0,21]
        ]
        let index = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % styles.count }
        Canvas { ctx, size in
            let cell = size.width / 5
            for (row, mask) in styles[index].enumerated() {
                for col in 0..<5 where mask & (16 >> col) != 0 {
                    let rect = CGRect(x: CGFloat(col)*cell, y: CGFloat(row)*cell, width: cell, height: cell)
                    ctx.fill(Path(rect), with: .foreground, style: FillStyle(antialiased: false))
                }
            }
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}
