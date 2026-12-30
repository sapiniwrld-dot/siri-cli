"""Builds the two shortcuts into shortcuts/build. Open a result to add it."""
import pathlib, plistlib, subprocess, uuid

here = pathlib.Path(__file__).parent
out = here / "build"
out.mkdir(exist_ok=True)


def action(name, **values):
    return {"WFWorkflowActionIdentifier": "is.workflow.actions." + name, "WFWorkflowActionParameters": values}


def output(of, name):
    value = {"OutputUUID": of, "Type": "ActionOutput", "OutputName": name}
    text = {"Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": value}}, "WFSerializationType": "WFTextTokenString"}
    return {"Value": value, "WFSerializationType": "WFTextTokenAttachment"}, text


def build(name, actions):
    workflow = {
        "WFWorkflowActions": actions, "WFWorkflowClientVersion": "1200", "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [],
        "WFWorkflowInputContentItemClasses": [], "WFWorkflowHasShortcutInputVariables": False,
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 3031607807, "WFWorkflowIconGlyphNumber": 59511},
    }
    raw = out / "unsigned.shortcut"
    raw.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
    subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", raw, "--output", out / f"{name}.shortcut"], check=True)
    raw.unlink()
    print("built", name)


open_script = """osascript -e 'tell application "Terminal"' -e 'activate' -e 'do script "~/.local/bin/siri --recent"' -e 'end tell'"""
build("Open Siri AI in Terminal", [
    action("runshellscript", Script=open_script, Shell="/bin/zsh", InputMode="to stdin"),
])

question, answer = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
build("Ask Terminal", [
    action("ask", UUID=question, WFAskActionPrompt="What do you want to ask?", WFInputType="Text"),
    action("runshellscript", UUID=answer, Script='"$HOME/.local/bin/siri" --ask', Shell="/bin/zsh", InputMode="to stdin", Input=output(question, "Ask for Input")[0]),
    action("speaktext", WFText=output(answer, "Shell Script Result")[1]),
])
