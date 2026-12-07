// 3.4.7 (petición suya): aspecto píxel EXCLUSIVO de Yax IA. Arte original dibujado por píxeles (sin
// emojis ni imágenes externas): tarjeta ancha de Radios, carátula, fondo del reproductor y glifos de
// los controles. Solo se usa con la sesión Yax activa o en su tarjeta; el resto de la app no cambia.
// Los glifos SUSTITUYEN solo el dibujo del icono: cada botón conserva su acción, accesibilidad y gestos.
import SwiftUI

enum YaxPixelColor {
    case fixed(Int, Int, Int)
    case tint(Double, Double, Double) // desfase de tono respecto al violeta base, saturación, brillo
    func color(hue: Double) -> Color {
        switch self {
        case .fixed(let r, let g, let b): return Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        case .tint(let dh, let s, let v):
            var h = hue + dh
            h -= h.rounded(.down)
            return Color(hue: h, saturation: s, brightness: v)
        }
    }
}

enum YaxPixelData {
    /// Tono elegido en Ajustes > Yax (mismo valor que YaxDJ.tint).
    static var currentHue: Double { UserDefaults.standard.object(forKey: "yaxHue") as? Double ?? 0.78 }
    static let palette: [YaxPixelColor] = [
        .fixed(0, 0, 0),
        .tint(-0.0508, 0.571, 0.110),
        .fixed(255, 110, 180),
        .tint(0.0016, 0.569, 0.200),
        .fixed(90, 230, 255),
        .fixed(245, 245, 250),
        .fixed(235, 205, 130),
        .tint(0.0017, 0.553, 0.298),
        .fixed(255, 236, 170),
        .tint(-0.0022, 0.505, 0.420),
        .tint(-0.0593, 0.500, 0.557),
        .tint(0.0021, 0.520, 0.098),
        .tint(-0.0055, 0.447, 0.149),
        .fixed(255, 214, 102),
        .fixed(255, 205, 160),
        .fixed(120, 230, 255),
        .tint(-0.0657, 0.389, 0.141),
        .tint(-0.0679, 0.393, 0.220),
        .tint(-0.0717, 0.267, 0.588),
        .fixed(200, 70, 90),
        .tint(-0.1190, 0.500, 0.698),
        .fixed(70, 200, 230)
    ]
    static let card: [String] = [
        "ABBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA",
        "BCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCB",
        "BCDDDDDDDDDDEDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDFDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDEDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDFDDDDDDDDDDDDDDDDDDDDDDDDDDDGDDDDDDDDDDDDDDDDDDDDDDDDDDDDFDDDDDDDDCB",
        "BCDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDGGGGGGIDHDHDHDHDHDHDHDHDHDHDHDHDFDHDHDHDHCB",
        "BCHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDFFHDHDFFHDFFHDHFFDHFFDHDHDHDHDFFFFFFHDHFFDHDHDHDHDHDHDGGGGGGIIIDHDHDHDHDHDHDHFHDHDHDHDHFHDHDHDHDCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHFFHHFFBBHFFBHHHFBHFBBHHHHHHHHHBFFBBBHHFFBHHHHHHHHHHHGGGGGGIIIIIHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHFFBHFFBHHFFBHHHFFFFBHHHHHHHHHHHFFBHHHHFFBHHHHHHHHHHHGGGGGIIGIIIHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHHHHHHHHHHHHHHHHFFFFBBHFFFFHHHHFFBBHHHHHHHHHHHFFBHHHFFFFHHHHHHHHHHHGGGGIIIIIIIHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHFFFFBHHFFFFBHHHFFBHHHHHHHHHHHHFFBHHHFFFFBHHHHHHHHHGGGGIIIIIIIIIHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHFFBBHHFBBFBHHHFFBHHHHHHHHHHHHFFBHHHFBBFBHHHHHHHHHHGGIIIIIIIIIFHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHFFBHHHFFFFBHHFFFFHHHHHHHHHHHHFFBHHHFFFFBHHHHHHHHHHGIIIIIGIIIIHHHHHHHHHHHHHHHHHHHHHHHFHHHHHHHHCB",
        "BCHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHFFBHJFFBBFFHJFBBFBJFJHJHJHJHJFFBJHFFBBFFJHJHJHJHJHIIIIIIIIIIIHJHJHJHJHJHJHJHJHJHJHJHFHJHJHJHJCB",
        "BCJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJFFBJHFFBHFFBFFBJFFHJHJHJHFHFFFFFFJFFBJFFBJHJHJHJHJHIIIIIIIIIHJHJHJHJHJHJHJHJHJHJHJHJFJHJHJHJHCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJBBJJJBBJJBBJBBJJBBJJJJJJJJJBBBBBBJBBJJBBJJJJJJJJJJJIIIIIIIJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJIJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJEJJJJJJJJJJJFJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJFJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJEEEJJEJJEJJEEEJJJJJEEEJJEEEEJEJJEJJEEJJJEEEJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJEBBJEBJEBEJBBBJJJJJEBBJEBBBBEEEEBJEEBJEJBBBJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJKEBJKEBJEBEEKJKJKJKJEBKJEBKJKEEEEBKEEBKEEJLLLLLLLJKJKJKJKJKJKJKJKJKJKJKFFJKJKJKJKJKJKJKJKJKJKJKCB",
        "BCKJKJKJKJKJKBBBBBBMMMMMKJKJKJKJKJKJKJKJKJKJKJKJKJKJKJEBKJEBKEBJEEEJKJKJKEBJKEEEEJEEEEBJEEBJKEEELLLLLLKJKJKJKJKJKJKJKJKJKJKJNNKJKJKJKJKJKJKJKJKJKJKMCB",
        "BCKKKKKLLLLBBOOOOOOBBMMMKKKKKKKKKKKLLLLLLLLLLKKKKKKKKKEBKKEBKEBKLBEBLLLLKEBKKEBBBBEBBEBEEEEKKKBEBLLPLLKKKKKKKKKKKKKKKKKKKKKKNNKKKKKKKKKKKKKFFKKKKKKMCB",
        "BCLLLLKLLLBCBOOOOOOBCBMMKKKKKKKKKKKLLLQLLLLLLKKKKKKKKKEBKKKEEKBEEEEBLLLLKEBKKEEEEKEBKEBEBBEBEEEEBLLLLLKKKKKKKKKKKKKKKKKKKKKKNNKKKKKKMMMMMMMCCKKKKKKMCB",
        "BCLLLLKLNBCCBOOOOOOBCCBMKKKKKKKKKKKQQQQQQQNLLKKKKKKKKKKBKKKKBBKKBBBBNLLLKKBKKKBBBBKBLLBLBLKBKBBBBLLLLLKKKKKKKKKKKKKKKMMMMFFKNNKKKKKKMMMMMMMCCKKKKKKMCB",
        "BCLLLLKLLBCEBOBOOBOBECBMKKKKKKKKKKQQQRRRQQQLLKKKKKKKKKKKKKKKKKKKLLLLLLLLKLLLLLLLLLLLLLLLLLKKKKKLNLLLLLMMMMMKKKKKKKKKKMMMMCCKNNKFFKKKMNMMMMMCCKKKKKKMCB",
        "BCLLLLKLLBCEBOBOOBOBECBMKKKKKKKKKQQRRRRRRRQQLKKKKKKKKKNNNKKNNKKNLLNLLLLLKNNNLNLLNLLLLLLNLLNKKNNLNNNNLLMMMMMKKKKKKKKKKMNMMCCKNNKEEKKKMMMMMMMCCKKKKKKMCB",
        "BCLLLLKLNBCEBOOOOOOBECBMKKKKKKKKQQRSSRRRRRRQQKKKKKKKKNKBBBNKBNKNNNNBLLLLNLBBBNBLNBLLLLLNBLNBNLBNLBNNBLMMMMMKLLLLLLLLLMMMMCCKNNKEEKKKMMMMFFMCCKKKKKKMCB",
        "BCLLLLKLLBCCBOTTTTOBCCBMKUKUKUKUQQRRRQCQRRRQQUKUKUKUKNBUKUNBKNBNNBNBLLLLNNLLLNBLNBLLLLLLNNLBNBLNBLNBBLMMMMMULLLLLLLLLMMMMCCUNNKEEUKUMMMMEEMCCUKUKUKMCB",
        "BCLLLLULLLBCBOOTTOOBCBMMUKUKUKUKQRRRQCCCQRRRQKLLLLLLLNBKUKNBUNBNBNNBLLLLUNNNLNBLNBLLLLLLNNBLNBLNBNLBLLMMMMMKLLLLLLLLLMFFMCCKNNUEEKUKMMMMEEMCCKUKUKUMCB",
        "BCLLLLULPLLBBOOOOOOBBMMMUUUUUUUQQRRRCCBCCRRRQQLLLLLLLNBUMMNBMNBNBNNBNLLLULBNBNBLNBLLLLLLNNBLNBLNNNBLLLMMMMMULLLLLLLLLMEEMCCUNNUEEUFFMMMMEEMCCMMMMMMMCB",
        "BCLLLLULLLLLBBVVVVBBMMMMUUUUUUUUQRRRQCCCQRRRQULNLLLLLNNNNMMNNMBNBLNBLLLLNNNNBLNNLBLLLLLLNNBLLNNLNNNNLLMMMMMULLLLLLLLLMEEMCCLNNLEELCCMNMMEEMCCMMMMMMMCB",
        "BCLLLLULLLLBVVVVVVVVBMMMUMMMMMMMQQRRRQCQRRRQQULLLLLLLLLBBBMMBBMUBLLBLLLLUBBBBLLBBLLLNLLLLBBLLLBBLBBBBLMMMMMULNLLPLLLLMEEMCCLNNLEELCCMFFMEEMCCNMMNMMMCB",
        "BCLLLLULLLBVVVEVVEVVVBMMUMMMMMMMQQRRRRRRRRRQQULLLLLLLLLUMMMMMMMULLLLNLLLULLLLLLLPLLLLLLLLLLLLLLLLLLLLLMMMMMULLLLLLLLLMEEMCCLNNLEELCCMNNMEEMCCMMMMMMMCB",
        "BCLLLLULLLBVVVVVVVVVVBMMUMMMMMMMPQQRRRRRRRQQLULNLLNLLLLUMMMMMMMULLLLLLLLULLLLLLLLLLLLLLLLLLLLLLLNLLNLLMMMMMULLLLLLLLLMEEMCCLNNLEELCCMNNMEEMCCMMMMMMMCB",
        "BCLLLLULLLBBBBBBBBBBBBMMUMMMMMMMMMQQQRRRQQQLLULLLLLLLLLUMMMMPMMULLLLLLLLULLLLLLLLLLLLLLPLLLNLLLLLLLLLLMMMMMULPLLNLLLLMEEMCCLNNLEELCCMNNMEEMCCPMMNMMMCB",
        "BCLLLLULLLLPLLLUMMMMMMMMUMMMMMMMMMMQQQQQQQLLLULLLLLLLLLUMMMMMMMULNLLLLLLULPLLLLLLLLLLLLLLLLLLLLLLLLLLLMNMMMULLLLLLLLLMEEMCCLNNLEELCCMNNMEEMCCMMMMMMMCB",
        "BCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCB",
        "ABBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA"
    ]
    static let cover: [String] = [
        "ABBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA",
        "BCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCB",
        "BCDDDDDDEDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDEDDDDDDEDDDDDDDDDDDDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDEDDDDDGDDDDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDGGGGGGIDDDDDDDCB",
        "BCDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDGGGGGGIIIDDDDDDCB",
        "BCHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDGGGGGGIIIIIDHDHDCB",
        "BCDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHGGGGGIIGIIIEDHDHCB",
        "BCHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDHDEDHDHDGGGGIIIIIIIDHDHDCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHGGGGIIIIIIIIIHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHGGIIIIIIIIIHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHGIIIIIGIIIIHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHIIIIIIIIIIIHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHIIIIIIIIIHHHHHHCB",
        "BCHHHHHHHHHHHHHFHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHIIIIIIIHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHIHHHHHHHHHHCB",
        "BCHHHHHHHHFHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHEHHHHHHHHHHHHHHHHHHHHHHHHHCB",
        "BCHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHCB",
        "BCHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJCB",
        "BCJHJHJHJHJHJHJHJHJHJHJEJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHEHCB",
        "BCHJHJHEHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJHJCB",
        "BCJJJJJJJFJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJBBBBBBBBBBBBJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJJJJJBBBBBBBBBBBBJJJJJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJBBBBOOOOOOOOOOOOBBBBJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJJJBBBBOOOOOOOOOOOOBBBBJJJJJJJJJJJJJJJJJJJJCB",
        "BCJJJJJJJJJJJJJJJJJJBBCCBBOOOOOOOOOOOOBBCCBBJJJJJJJJJJJJJJJJJJCB",
        "BCKJKJKJKJKJKJKJKJKJBBCCBBOOOOOOOOOOOOBBCCBBKJKJKJKJKJKJKJKJKJCB",
        "BCJKJKJKJKJKJKJKJKBBCCCCBBOOOOOOOOOOOOBBCCCCBBJKJKJKJKJKJKJKJKCB",
        "BCKKKKKKKKKKKKKKKKBBCCCCBBOOOOOOOOOOOOBBCCCCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKKKKKKKKKKBBCCEEBBOOBBOOOOBBOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKKKKKKKKKKBBCCEEBBOOBBOOOOBBOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLLLLLLLLLBBCCEEBBOOBBOOOOBBOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLLLLLLLLLBBCCEEBBOOBBOOOOBBOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLPLLPLLLLBBCCEEBBOOOOOOOOOOOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLLLLLLLLLBBCCEEBBOOOOOOOOOOOOBBEECCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLLLLLLLLLBBCCCCBBOOTTTTTTTTOOBBCCCCBBKKKKKKKKKKKKKKKKCB",
        "BCKKKKKKKLNLLNLLLLBBCCCCBBOOTTTTTTTTOOBBCCCCBBKKKKKKKKKKKKKKKKCB",
        "BCMMMMMMMLLLLLLLLLKKBBCCBBOOOOTTTTOOOOBBCCBBMKMMMMMMMMKKKKKKKMCB",
        "BCMMMMMMMLLLLLLLLLKKBBCCBBOOOOTTTTOOOOBBCCBBMKMMMMMMMMKKKKKKKMCB",
        "BCMMMMMMMLLLLPLLPLKUKUBBBBOOOOOOOOOOOOBBBBMMMUMMMMMMMMKUKUKUKMCB",
        "BCMMMMMMMQLLLLLLLLUKUKBBBBOOOOOOOOOOOOBBBBMMMKMMMMMMMMUKUKUKUMCB",
        "BCMMMMQQQQQQQLLLLLUUUUUUBBBBVVVVVVVVBBBBMMMMMUMMMMMMMFFUUUUUUMCB",
        "BCMMNQQQRRRQQQLLNLUUUUUUBBBBVVVVVVVVBBBBMMNMMUMPMMMMMCCUUUUUUMCB",
        "BCMMQQRRRRRRRQQLLLUUUUBBVVVVVVVVVVVVVVVVBBMMMUMMMMMMMCCUUUUUUMCB",
        "BCMQQRSSRRRRRRQQLLUUUUBBVVVVVVVVVVVVVVVVBBMMMUMMMMFFMCCMMMMMMMCB",
        "BCMQQRRRQCQRRRQQLLUMBBVVVVVVEEVVVVEEVVVVVVBBMUMPMMEEMCCMFFMMMMCB",
        "BCMQRRRQCCCQRRRQLLUMBBVVVVVVEEVVVVEEVVVVVVBBMUMMMMEEMCCNNNNMMMCB",
        "BCQQRRRCCBCCRRRQQLUMBBVVVVVVVVVVVVVVVVVVVVBBMUMMMMEEMCCMNNMMMMCB",
        "BCMQRRRQCCCQRRRQNLUMBBVVVVVVVVVVVVVVVVVVVFFBMUMFFMEEMCCMNNMMMMCB",
        "BCMQQRRRQCQRRRQQLLUMBBBBBBBBBBBBBBBBBBBBBEEBMUMNNMEEMCCMNNMFFMCB",
        "BCMQQRRRRRRRRRQQLLUMBBBBBBBBBBBBBBBBBBBBBEEBMUMNNMEEMCCMNNMEEMCB",
        "BCMMQQRRRRRRRQQLLLUMMMMMMMMUMMMMMMMNMUMNMEEMFFMNNMEEMCCMNNMEEMCB",
        "BCMMMQQQRRRQQQLLLLUMMMMMMMMUMMMMMMMMMUMMMEEMCCMNNMEEMCCPNNMEEMCB",
        "BCMMMMQQQQQQQLLLLLUMMMMMMMMUMMMMMMMMMUMMMEEMCCMNNMEEMCCMNNMEEMCB",
        "BCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCB",
        "ABBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA"
    ]

    /// Glifos de los controles (# = pixel encendido).
    static func glyph(_ name: String) -> [String]? {
        switch name {
        case "prev": return ["#....#", "#...##", "#..###", "#.####", "#..###", "#...##", "#....#"]
        case "next": return ["#....#", "##...#", "###..#", "####.#", "###..#", "##...#", "#....#"]
        case "play": return ["#.....", "##....", "###...", "####..", "#####.", "####..", "###...", "##....", "#....."]
        case "pause": return ["###.###", "###.###", "###.###", "###.###", "###.###", "###.###", "###.###", "###.###", "###.###"]
        case "star": return ["....#....", "....#....", "...###...", "#########", ".#.....#.", "..#...#..", ".#..#..#.", "#.......#"]
        case "starFill": return ["....#....", "....#....", "...###...", "#########", ".#######.", "..#####..", ".#######.", "###...###"]
        case "dots": return ["###.###.###"]
        case "eq": return ["..#..#..#..", "..#..#..#..", "#####..#..#", "..#..#####.", "..#..#..#..", "..#..#..#.."]
        case "moon": return ["..####.", ".###...", "###....", "###....", "###....", ".###..#", "..####."]
        case "speakerLow": return ["..#...", ".##...", "####..", "####..", "####..", ".##...", "..#..."]
        case "speakerHigh": return ["..#....#.", ".##.#...#", "####..#.#", "####..#.#", "####..#.#", ".##.#...#", "..#....#."]
        case "lyrics": return ["#########", "#.......#", "#.#####.#", "#.......#", "#.###...#", "#########", "..##.....", "..#......"]
        case "queue": return ["#.######", "........", "#.######", "........", "#.######", "........", "#.####.."]
        case "power": return ["...##...", "#..##..#", "#..##..#", "#......#", "#......#", ".#....#.", ".######."]
        default: return nil
        }
    }
    /// SF Symbol que sustituye cada glifo (los que no tienen equivalente conservan el icono del sistema).
    static func glyphName(forSymbol symbol: String) -> String? {
        switch symbol {
        case "backward.end.fill": return "prev"
        case "forward.end.fill": return "next"
        case "play.fill": return "play"
        case "pause.fill": return "pause"
        case "star": return "star"
        case "star.fill": return "starFill"
        case "ellipsis": return "dots"
        case "slider.vertical.3": return "eq"
        case "moon.zzz", "moon.zzz.fill": return "moon"
        case "power": return "power"
        case "speaker.fill": return "speakerLow"
        case "speaker.wave.3.fill": return "speakerHigh"
        case "quote.bubble": return "lyrics"
        case "list.bullet": return "queue"
        default: return nil
        }
    }
}

/// Dibuja un arte indexado (filas de letras = índices de la paleta) escalado en píxeles nítidos.
struct YaxPixelArt: View {
    let rows: [String]
    var hue: Double = 0.78
    var body: some View {
        Canvas { context, size in
            guard let first = rows.first, !rows.isEmpty else { return }
            let cols = first.count
            let cell = max(1, min(size.width / CGFloat(cols), size.height / CGFloat(rows.count)))
            let width = cell * CGFloat(cols), height = cell * CGFloat(rows.count)
            let ox = (size.width - width) / 2, oy = (size.height - height) / 2
            let colors = YaxPixelData.palette.map { $0.color(hue: hue) }
            for (y, row) in rows.enumerated() {
                var x = 0
                let chars = Array(row.utf8)
                while x < chars.count {
                    let code = Int(chars[x]) - 65
                    var run = 1
                    while x + run < chars.count, chars[x + run] == chars[x] { run += 1 }
                    if code >= 0, code < colors.count {
                        context.fill(Path(CGRect(x: ox + CGFloat(x) * cell, y: oy + CGFloat(y) * cell,
                                                 width: CGFloat(run) * cell + 0.5, height: cell + 0.5)),
                                     with: .color(colors[code]))
                    }
                    x += run
                }
            }
        }
    }
}

/// Forma de píxeles de un glifo: toma el color de primer plano del contexto (foregroundStyle).
struct YaxPixelGlyphShape: Shape {
    let rows: [String]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = rows.first else { return path }
        let cols = first.count
        let cell = min(rect.width / CGFloat(cols), rect.height / CGFloat(rows.count))
        let ox = rect.midX - cell * CGFloat(cols) / 2, oy = rect.midY - cell * CGFloat(rows.count) / 2
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch == "#" {
                path.addRect(CGRect(x: ox + CGFloat(x) * cell, y: oy + CGFloat(y) * cell, width: cell + 0.3, height: cell + 0.3))
            }
        }
        return path
    }
}

/// Icono de control: con la sesión Yax activa dibuja el glifo píxel; si no, el SF Symbol de siempre.
struct YaxIcon: View {
    let symbol: String
    let pixel: Bool
    var size: CGFloat = 24
    var body: some View {
        if pixel, let name = YaxPixelData.glyphName(forSymbol: symbol), let rows = YaxPixelData.glyph(name) {
            let cols = CGFloat(rows.first?.count ?? 1)
            let tall = CGFloat(rows.count)
            YaxPixelGlyphShape(rows: rows)
                .frame(width: size * cols / max(cols, tall), height: size * tall / max(cols, tall))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: symbol).font(.system(size: size * 1.1))
        }
    }
}

/// Tarjeta ancha (doble ancho) de Yax IA en Radios.
struct YaxPixelCardArt: View {
    let hue: Double
    var body: some View {
        YaxPixelArt(rows: YaxPixelData.card, hue: hue)
            .aspectRatio(CGFloat(YaxPixelData.card.first?.count ?? 150) / CGFloat(YaxPixelData.card.count), contentMode: .fit)
    }
}

/// Fondo píxel del reproductor de Yax IA: franjas con trama y ciudad nocturna abajo, tenues y sin tocar nada.
struct YaxPixelBackdrop: View {
    let hue: Double
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 8
            let rowsCount = Int(size.height / cell) + 1
            let cols = Int(size.width / cell) + 1
            let bands = 6
            for r in 0..<rowsCount {
                let band = min(bands - 1, r * bands / max(1, rowsCount))
                let v = 0.10 + Double(band) * 0.025
                let shade = Color(hue: hue, saturation: 0.55, brightness: v)
                for c in 0..<cols where (r + c) % 2 == 0 || r % (max(2, rowsCount / bands)) > 1 {
                    context.fill(Path(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell + 0.5, height: cell + 0.5)), with: .color(shade))
                }
            }
            // Ciudad: bloques de altura fija pseudoaleatoria (determinista) pegados abajo.
            var seed: UInt32 = 7
            var x: CGFloat = 0
            while x < size.width {
                seed = seed &* 1664525 &+ 1013904223
                let w = CGFloat(2 + Int(seed >> 28) % 3) * cell
                let h = CGFloat(2 + Int(seed >> 24) % 6) * cell
                context.fill(Path(CGRect(x: x, y: size.height - h, width: w, height: h)), with: .color(Color(hue: hue, saturation: 0.5, brightness: 0.06)))
                if Int(seed >> 20) % 3 == 0 {
                    context.fill(Path(CGRect(x: x + cell, y: size.height - h + cell, width: cell * 0.6, height: cell * 0.6)), with: .color(Color(red: 1, green: 0.84, blue: 0.4).opacity(0.5)))
                }
                x += w
            }
        }
        .opacity(0.55)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Barra de píxeles (progreso y volumen de Yax IA). Solo dibuja: el Slider real queda encima, casi
/// transparente, y conserva su arrastre, su accesibilidad y su lógica; esta vista nunca recibe toques.
struct YaxPixelBar: View {
    let fraction: Double
    var hue: Double = 0.78
    var body: some View {
        Canvas { context, size in
            let f = min(1, max(0, fraction.isFinite ? fraction : 0))
            let segment: CGFloat = 6, gap: CGFloat = 2, height: CGFloat = 12
            let pitch = segment + gap
            let count = max(1, Int((size.width - 8) / pitch))
            let originX = (size.width - CGFloat(count) * pitch + gap) / 2
            let top = (size.height - height) / 2
            let lit = Int((Double(count) * f).rounded(.down))
            let on = Color(hue: hue, saturation: 0.55, brightness: 0.95)
            let off = Color(white: 1, opacity: 0.14)
            for index in 0..<count {
                let rect = CGRect(x: originX + CGFloat(index) * pitch, y: top, width: segment, height: height)
                context.fill(Path(rect), with: .color(index < lit ? on : off))
            }
            // Tirador cuadrado con borde, en la posición actual.
            let knobX = min(size.width - 6, max(6, originX + (CGFloat(count) * pitch - gap) * CGFloat(f)))
            let knob = CGRect(x: knobX - 5, y: top - 3, width: 10, height: height + 6)
            context.fill(Path(knob.insetBy(dx: -2, dy: -2)), with: .color(.black.opacity(0.85)))
            context.fill(Path(knob), with: .color(.white))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Control deslizante de píxeles (progreso y volumen de Yax IA): el arrastre lo gestiona esta vista
/// directamente, sin un Slider invisible encima. Cada pantalla pasa la misma lógica que usaba el Slider.
struct YaxPixelSlider: View {
    let fraction: Double
    let label: String
    let valueText: String
    var hue: Double = YaxPixelData.currentHue
    let began: () -> Void
    let changed: (Double) -> Void
    let ended: (Double) -> Void
    let adjust: (AccessibilityAdjustmentDirection) -> Void
    @State private var dragging = false
    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            YaxPixelBar(fraction: fraction, hue: hue)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging { dragging = true; began() }
                        changed(min(1, max(0, Double(value.location.x / width))))
                    }
                    .onEnded { value in
                        dragging = false
                        ended(min(1, max(0, Double(value.location.x / width))))
                    })
        }
        .frame(height: 32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in adjust(direction) }
    }
}
