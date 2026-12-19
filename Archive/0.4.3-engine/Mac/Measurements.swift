import Foundation

// Parse only whole, labelled values. A BPM, cue number or library duration
// inside a longer accessibility description cannot become a transport signal.
enum Measurement {
    static func time(_ raw:String) -> Double? {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:",",with:".")
        guard text.count<90,text.contains(":") else{return nil}
        let pattern = #"(?i)^(?:(?:(?:track|playback) )?(?:remaining|elapsed|time remaining|time elapsed|position|time)(?: time)?[ :]+)?[-+]?\s*((?:\d{1,2}:)?\d{1,3}:[0-5]\d(?:\.\d{1,3})?)(?:\s*(?:/|of)\s*\d{1,3}:[0-5]\d(?:\.\d{1,3})?)?$"#
        guard let match=text.range(of:pattern,options:.regularExpression),
              let value=text[match].range(of:#"(?:\d{1,2}:)?\d{1,3}:[0-5]\d(?:\.\d{1,3})?"#,options:.regularExpression)
        else{return nil}
        let parts=text[value].split(separator:":").compactMap {Double($0)}
        guard parts.count==2 || (parts.count==3 && parts[1]<60) else{return nil}
        return parts.reduce(0){$0*60+$1}
    }

    static func fader(_ raw:String) -> Double? {
        let text=raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:",",with:".")
            .replacingOccurrences(of:#"^cross[ -]?fader[ :]+"#,with:"",options:.regularExpression)
        if ["center","centre","middle"].contains(text) {return 0}
        if ["left","full left"].contains(text) {return -100}
        if ["right","full right"].contains(text) {return 100}
        guard text.range(of:#"^(?:(?:left|right)\s+)?[-+]?\d+(?:\.\d+)?\s*%?(?:\s+(?:left|right))?$"#,options:.regularExpression) != nil else{return nil}
        let words=text.components(separatedBy:.whitespaces).filter{!$0.isEmpty && $0 != "%"}
        guard words.count<=2,let n=words.compactMap({Double($0.replacingOccurrences(of:"%",with:""))}).first,n.isFinite else{return nil}
        if words.contains("left") || words.contains("right") {
            guard (0...100).contains(n) else{return nil}
            return words.contains("left") ? -n : n
        }
        return n
    }
}
