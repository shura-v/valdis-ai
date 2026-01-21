import Foundation

enum SummarizerPrompt {
    static let text = """
    Summarize the conversation above concisely for future turns.
    Return only the summary text, starting with "Conversation summary:".
    """
}
