"""MicrophoneTrustPrompt mutants (Sources/SillMenuBar/MicrophoneTrustPrompt.swift): each changes the alert in one
place, must compile and make mic-trust-prompt/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillMenuBar/MicrophoneTrustPrompt.swift"
M = [
    # Return must stay on Don't Allow: swap the two key equivalents.
    ("Return allows the microphone", F,
     ['allow.keyEquivalent = ""', 'refuse.keyEquivalent = "\\r"'],
     ['allow.keyEquivalent = "\\r"', 'refuse.keyEquivalent = ""']),
    # The question's apostrophe is the curly one the product uses.
    ("a straight apostrophe in the question", F,
     '"Allow this Mac to use \\(phone)’s microphone?"',
     '"Allow this Mac to use \\(phone)\'s microphone?"'),
    # The informative text is both sentences.
    ("the informative text without its second sentence", F,
     'while it is connected. AppShare asks once for this phone."',
     'while it is connected."'),
]
sys.exit(0 if module.mutate("mic-trust-prompt", M, sys.argv[1]) else 1)
