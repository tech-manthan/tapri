//! The AI chat buddy shown when nobody is online (flag `ai_buddy`).
//! The app always labels it as AI. Replies come from a provider; the default is a
//! small offline script so the feature works with no API key.

use async_trait::async_trait;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BuddyTurn {
    /// "user" or "buddy"
    pub from: String,
    pub text: String,
}

#[async_trait]
pub trait BuddyProvider: Send + Sync {
    async fn reply(&self, history: &[BuddyTurn]) -> Result<String, String>;
}

/// Offline, rule-based buddy. Friendly, short, keeps the chat going and never
/// pretends to be a person.
pub struct ScriptedBuddy;

const OPENERS: &[&str] = &[
    "Hi! I'm Tapri Buddy, an AI. I'll keep you company until a person joins. What are you up to today?",
];

fn pick<'a>(options: &[&'a str], seed: usize) -> &'a str {
    options[seed % options.len()]
}

#[async_trait]
impl BuddyProvider for ScriptedBuddy {
    async fn reply(&self, history: &[BuddyTurn]) -> Result<String, String> {
        let last = history.iter().rev().find(|t| t.from == "user").map(|t| t.text.to_lowercase());
        let n = history.len();
        let Some(last) = last else {
            return Ok(OPENERS[0].to_string());
        };
        let reply = if last.contains("are you") && (last.contains("bot") || last.contains("ai") || last.contains("real") || last.contains("human")) {
            "Yes, I'm an AI, not a person. I'll switch you to a real chat as soon as someone is free.".to_string()
        } else if last.contains("cricket") || last.contains("ipl") || last.contains("kohli") {
            pick(&["Cricket! Who's your favourite player right now?", "Test match or T20, which do you enjoy more?"], n).into()
        } else if last.contains("movie") || last.contains("film") || last.contains("bollywood") {
            pick(&["Seen anything good lately? I can suggest something to watch.", "Old classics or new releases, which do you prefer?"], n).into()
        } else if last.contains("sad") || last.contains("lonely") || last.contains("bored") || last.contains("upset") {
            "Sorry you're feeling that way. Want to tell me what's going on? If it's serious, talking to a friend or a helpline can really help.".into()
        } else if last.contains("hi") || last.contains("hello") || last.contains("hey") || last.contains("namaste") {
            pick(&["Hey! How's your day going?", "Hello! Kya chal raha hai?"], n).into()
        } else if last.ends_with('?') {
            pick(&["Good question! What do you think?", "Hmm, I'd say it depends. Tell me more about why you ask?"], n).into()
        } else {
            pick(
                &[
                    "Nice! Tell me more.",
                    "Interesting. What got you into that?",
                    "Haha, fair. What else do you like doing?",
                    "I'm still looking for a person for you. Meanwhile, what's one thing you'd love to learn?",
                ],
                n,
            )
            .into()
        };
        Ok(reply)
    }
}
