"""Regenerate the shareable iOS shortcut with Apple's shortcuts command on macOS."""
import plistlib
import subprocess
import tempfile
import uuid
from pathlib import Path

def build_workflow():
    actions = []

    def action(name, **params):
        actions.append(dict(WFWorkflowActionIdentifier="is.workflow.actions." + name,
                            WFWorkflowActionParameters=params))

    # Give the If actions a text-typed input even when Shortcuts resolves the URL input as generic content.
    command_id = str(uuid.uuid4()).upper()
    action("gettext", UUID=command_id, WFTextActionText=dict(
        WFSerializationType="WFTextTokenString",
        Value=dict(string="\ufffc", attachmentsByRange={"{0, 1}": dict(Type="ExtensionInput")}),
    ))
    command_output = dict(Type="Variable", Variable=dict(
        WFSerializationType="WFTextTokenAttachment",
        Value=dict(Type="ActionOutput", OutputName="Text", OutputUUID=command_id),
    ))

    for command, states in (("on", (True,)), ("off", (False,)), ("restart", (False, None, True))):
        group = str(uuid.uuid4()).upper()
        action("conditional", GroupingIdentifier=group, WFControlFlowMode=0, WFCondition=4,
               WFInput=command_output, WFConditionalActionString=dict(
                   WFSerializationType="WFTextTokenString", Value=dict(string=command),
               ))
        for state in states:
            if state is None:
                action("delay", WFDelayTime=1)
            else:
                # Shortcuts displays “Turn” for the operation whose stored value is “set”.
                action("personalhotspot.set", OnValue=state, operation="set")
        action("conditional", GroupingIdentifier=group, WFControlFlowMode=2)

    reconnect_group = str(uuid.uuid4()).upper()
    action("conditional", GroupingIdentifier=reconnect_group, WFControlFlowMode=0, WFCondition=4,
           WFInput=command_output, WFConditionalActionString=dict(
               WFSerializationType="WFTextTokenString", Value=dict(string="reconnect"),
           ))
    action("airplanemode.set", OnValue=True, WFOperation="Turn")
    action("delay", WFDelayTime=2)
    action("airplanemode.set", OnValue=False, WFOperation="Turn")
    action("conditional", GroupingIdentifier=reconnect_group, WFControlFlowMode=2)

    dev_mode_group = str(uuid.uuid4()).upper()
    action("conditional", GroupingIdentifier=dev_mode_group, WFControlFlowMode=0, WFCondition=4,
           WFInput=command_output, WFConditionalActionString=dict(
               WFSerializationType="WFTextTokenString", Value=dict(string="developer_mode"),
           ))
    url_id = str(uuid.uuid4()).upper()
    action("url", UUID=url_id, WFURLActionURL="prefs:root=Privacy&path=DeveloperModeController")
    action("openurl", WFInput=dict(
        WFSerializationType="WFTextTokenString",
        Value=dict(
            string="\ufffc",
            attachmentsByRange={"{0, 1}": dict(Type="ActionOutput", OutputName="URL", OutputUUID=url_id)},
        ),
    ))
    action("conditional", GroupingIdentifier=dev_mode_group, WFControlFlowMode=2)

    return dict(WFWorkflowActions=actions, WFWorkflowHasShortcutInputVariables=True,
                WFWorkflowIcon=dict(WFWorkflowIconStartColor=463140863, WFWorkflowIconGlyphNumber=59511),
                WFWorkflowInputContentItemClasses=["WFStringContentItem"], WFWorkflowTypes=[],
                WFWorkflowMinimumClientVersion=900, WFWorkflowClientVersion="3100")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "SignOs 连接助手.shortcut"
        output = Path(folder) / "SignOsConnector.shortcut"
        path.write_bytes(plistlib.dumps(build_workflow(), fmt=plistlib.FMT_BINARY))
        subprocess.run(["shortcuts", "sign", "--mode", "anyone", "-i", path, "-o", output], check=True)
        resource = Path(__file__).resolve().parents[1] / "Feather/Resources/SignOsConnector.shortcut"
        resource.write_bytes(output.read_bytes())
