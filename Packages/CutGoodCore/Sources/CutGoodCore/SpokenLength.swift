import Foundation

/// How long a token takes to say, from the words it is read as rather than its letters. A number
/// is short on the page and long in the mouth: "777s" is "seven seven sevens", "787-10" "seven
/// eighty seven dash ten", "2016" "twenty sixteen", "40%" "forty percent", "$180" "dollars one
/// hundred eighty". `MissedSpeech` uses it so a number's own sound isn't taken for missed speech.
public enum SpokenLength {
    /// A syllable at an ordinary reading pace.
    public static let syllableUs: Int64 = 140_000

    public static func hasDigit(_ text: String) -> Bool { text.contains { $0.isASCII && $0.isNumber } }

    /// How long `text` takes to say: its syllables at `syllableUs` each.
    public static func us(_ text: String) -> Int64 { Int64(max(1, syllables(text))) * syllableUs }

    public static func syllables(_ text: String) -> Int { words(text).reduce(0) { $0 + syllableCount($1) } }

    /// The words `text` is likely read as.
    public static func words(_ text: String) -> [String] {
        var t = text.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?\"'()“”‘’"))
        t = t.replacingOccurrences(of: "%", with: " percent ").replacingOccurrences(of: "$", with: " dollars ")
            .replacingOccurrences(of: "£", with: " pounds ").replacingOccurrences(of: "€", with: " euros ")
        var out: [String] = []
        var rest = Substring(t)
        while let c = rest.first {
            if c.isASCII, c.isNumber {
                // Digits, with thousands commas and one decimal point.
                var digits = "", fraction: String?
                while let d = rest.first, d.isASCII, d.isNumber || d == "," || (d == "." && fraction == nil && rest.dropFirst().first?.isNumber == true) {
                    if d == "." { fraction = "" } else if d != "," { if fraction != nil { fraction! += String(d) } else { digits += String(d) } }
                    rest = rest.dropFirst()
                }
                out += say(digits)
                if let fraction, !fraction.isEmpty { out += ["point"] + fraction.compactMap { $0.wholeNumberValue }.map { ones[$0] } }
            } else if c.isLetter {
                let word = String(rest.prefix { $0.isLetter }); rest = rest.dropFirst(word.count)
                if word.lowercased() == "s", let last = out.last { out[out.count - 1] = last + "s" }
                else if word.count <= 3, word == word.uppercased() { out += word.map { $0.lowercased() } }
                else { out.append(word.lowercased()) }
            } else {
                if c == "-" || c == "–" { out.append("dash") }
                rest = rest.dropFirst()
            }
        }
        return out
    }

    static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    static let teens = ["ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    static func two(_ n: Int) -> [String] {
        if n < 10 { return [ones[n]] }
        if n < 20 { return [teens[n - 10]] }
        return [tens[n / 10]] + (n % 10 > 0 ? [ones[n % 10]] : [])
    }

    static func under1000(_ n: Int) -> [String] {
        n < 100 ? two(n) : [ones[n / 100], "hundred"] + (n % 100 > 0 ? two(n % 100) : [])
    }

    /// A digit string as it is usually read: years in pairs (2016 twenty sixteen), aircraft types
    /// (777 seven seven seven, 787 seven eighty seven, A330 a three thirty), other numbers in full.
    static func say(_ digits: String) -> [String] {
        guard !digits.isEmpty else { return [] }
        guard digits.count <= 15, let n = Int(digits) else { return digits.compactMap { $0.wholeNumberValue }.map { ones[$0] } }
        let d = Array(digits)
        if digits.count > 1, d[0] == "0" { return d.compactMap { $0.wholeNumberValue }.map { ones[$0] } }
        if d.count == 4, (1900...2099).contains(n) {
            if (2000...2009).contains(n) { return ["two", "thousand"] + (n % 10 > 0 ? [ones[n % 10]] : []) }
            return two(n / 100) + (n % 100 > 0 ? two(n % 100) : ["hundred"])
        }
        if d.count == 3, d[0] == d[1], d[1] == d[2] { return d.compactMap { $0.wholeNumberValue }.map { ones[$0] } }
        if d.count == 3, d[0] == "3" || d[0] == "7", d[1] != "0" { return [ones[n / 100]] + two(n % 100) }
        var out: [String] = [], left = n
        for (size, name) in [(1_000_000_000_000, "trillion"), (1_000_000_000, "billion"), (1_000_000, "million"), (1_000, "thousand")] where left >= size {
            out += under1000(left / size) + [name]; left %= size
        }
        if left > 0 || out.isEmpty { out += under1000(left) }
        return out
    }

    /// Vowel groups, a silent final "e" taken off: a rough count that is right for number words.
    static func syllableCount(_ word: String) -> Int {
        let w = word.lowercased().filter { $0.isASCII && $0.isLetter }
        guard !w.isEmpty else { return 0 }
        var n = 0, inVowel = false
        for c in w { let vowel = "aeiouy".contains(c); if vowel && !inVowel { n += 1 }; inVowel = vowel }
        if w.hasSuffix("e"), !w.hasSuffix("le"), !w.hasSuffix("ee"), n > 1 { n -= 1 }
        return max(1, n)
    }
}
