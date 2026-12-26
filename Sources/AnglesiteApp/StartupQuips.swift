import Foundation
import AnglesiteCore

/// The jokes on the status line while a preview starts: text memes of the early internet, sorted by
/// the phase that they fit.
///
/// They say nothing about the real progress: the bar and the panels do, and VoiceOver reads the plain
/// message of the phase in place of the joke. Leave out jokes that mock a person or a group, jokes
/// with a coarse source, song lyrics and brand names.
enum StartupQuips {
    static func lines(for phase: StartupPhase) -> [String] {
        switch phase {
        case .launching:
            return [
                String(localized: "Nobody pick up the phone…", comment: "Joke: a phone call used to cut a dial-up connection."),
                String(localized: "Dialing the information superhighway…", comment: "Joke: a name for the internet in the 1990s."),
                String(localized: "Unclogging the series of tubes…", comment: "Joke: a famous wrong description of the internet, 2006."),
                String(localized: "Waking up the dancing hamsters…", comment: "Joke: a web page of dancing hamsters, 1998."),
                String(localized: "Teaching the baby to dance…", comment: "Joke: an animation of a dancing baby, 1996."),
                String(localized: "Waxing the surfboard to surf the web…", comment: "Joke: “surfing the web”."),
                String(localized: "BRB, looking for more RAM…", comment: "Joke: BRB is chat shorthand for “be right back”."),
            ]
        case .building:
            return [
                String(localized: "All your base are belong to you…", comment: "Joke: a badly translated video game line, with “us” changed to “you”."),
                String(localized: "Im in ur Mac, buildin ur website…", comment: "Joke: the misspelled captions of early picture memes."),
                String(localized: "Under construction. Mind the digging guy…", comment: "Joke: the road-work pictures on unfinished web pages."),
                String(localized: "Reticulating angle brackets…", comment: "Joke: nonsense progress messages in city-building games."),
                String(localized: "Lining up the invisible spacer GIFs…", comment: "Joke: early web pages used invisible pictures for layout."),
                String(localized: "Turning <blink> on. Turning <blink> off…", comment: "Joke: the HTML tag that made text blink. Don’t translate the tag."),
                String(localized: "Translating to 1337 5p34k…", comment: "Joke: “leet speak”, which writes letters as digits."),
                String(localized: "O RLY? YA RLY…", comment: "Joke: an owl picture that says “Oh, really?” and “Yeah, really.”"),
                String(localized: "Enthusiasm level: over 9000…", comment: "Joke: a power level in an animated series."),
                String(localized: "Doing a barrel roll…", comment: "Joke: advice from a video game."),
                String(localized: "I can has website? Soon…", comment: "Joke: the bad grammar of cat pictures."),
            ]
        case .connecting:
            return [
                String(localized: "Adding a hit counter. You are visitor 000001…", comment: "Joke: visitor counters on early home pages."),
                String(localized: "Signing your own guestbook…", comment: "Joke: guestbooks on early home pages."),
                String(localized: "Joining a webring: previous, random, next…", comment: "Joke: rings of linked home pages."),
                String(localized: "Forwarding this to 10 friends for good luck…", comment: "Joke: chain e-mails."),
                String(localized: "Best viewed in any browser…", comment: "Joke: “Best viewed in…” badges on early web pages."),
                String(localized: "On the web, nobody knows you’re a dog…", comment: "Joke: nobody can see who you are on the internet."),
                String(localized: "404: No problems found…", comment: "Joke: the web’s “404 Not Found” error."),
                String(localized: "The cake is not a lie…", comment: "Joke: a warning on a wall in a video game, turned round."),
            ]
        case .ready:
            return [String(localized: "w00t!!!1!eleven", comment: "Joke: a misspelled cheer with too many exclamation marks.")]
        case .idle, .failed:
            return []
        }
    }
}
