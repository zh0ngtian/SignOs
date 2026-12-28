"""Regenerate the shareable iOS shortcut with Apple's shortcuts command on macOS."""
import plistlib
import subprocess
import tempfile
import uuid
from pathlib import Path

actions = []


def action(name, **params):
    actions.append(dict(WFWorkflowActionIdentifier="is.workflow.actions." + name,
                        WFWorkflowActionParameters=params))


def branch(command, states):
    group = str(uuid.uuid4()).upper()
    shortcut_input = dict(WFSerializationType="WFTextTokenAttachment", Value=dict(Type="ExtensionInput"))
    action("conditional", GroupingIdentifier=group, WFControlFlowMode=0, WFCondition=4,
           WFInput=dict(Type="Variable", Variable=shortcut_input), WFConditionalActionString=command)
    for state in states:
        if state is None:
            action("delay", WFDelayTime=1)
        else:
            action("personalhotspot.set", OnValue=state, WFSettingOperation="Turn")
    action("conditional", GroupingIdentifier=group, WFControlFlowMode=2)


branch("on", [True])
branch("off", [False])
branch("restart", [False, None, True])
workflow = dict(WFWorkflowActions=actions, WFWorkflowHasShortcutInputVariables=True,
                WFWorkflowIcon=dict(WFWorkflowIconStartColor=463140863, WFWorkflowIconGlyphNumber=59511),
                WFWorkflowInputContentItemClasses=["WFStringContentItem"], WFWorkflowTypes=[],
                WFWorkflowMinimumClientVersion=900, WFWorkflowClientVersion="3100")
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "SignOs 热点助手.shortcut"
    path.write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
    subprocess.run(["shortcuts", "sign", "--mode", "anyone", "-i", path, "-o",
                    Path(__file__).resolve().parents[1] / "Feather/Resources/SignOsHotspot.shortcut"], check=True)
