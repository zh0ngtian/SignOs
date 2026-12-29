"""Verify that the packaged connection helper requests explicit hotspot, cellular-data, and developer-mode actions."""

import plistlib
import unittest

from PersonalSigning.hotspot import build_workflow


class HotspotShortcutTests(unittest.TestCase):
    def test_each_command_requests_the_correct_hotspot_and_airplane_states(self):
        workflow = plistlib.loads(plistlib.dumps(build_workflow(), fmt=plistlib.FMT_BINARY))
        branches = {}
        command = None
        for action in workflow["WFWorkflowActions"]:
            kind = action["WFWorkflowActionIdentifier"]
            parameters = action["WFWorkflowActionParameters"]
            if kind == "is.workflow.actions.conditional":
                if parameters["WFControlFlowMode"] == 0:
                    command = parameters["WFConditionalActionString"]["Value"]["string"]
                    branches[command] = []
                else:
                    command = None
            elif kind == "is.workflow.actions.personalhotspot.set":
                self.assertIn(command, branches)
                self.assertEqual(parameters["operation"], "set")
                self.assertIs(type(parameters["OnValue"]), bool)
                branches[command].append(("hotspot", parameters["OnValue"]))
            elif kind == "is.workflow.actions.cellulardata.set":
                self.assertIn(command, branches)
                self.assertEqual(parameters["operation"], "set")
                self.assertIs(type(parameters["OnValue"]), bool)
                branches[command].append(("cellular", parameters["OnValue"]))
            elif kind == "is.workflow.actions.delay":
                self.assertIn(command, branches)
                branches[command].append(("delay", parameters["WFDelayTime"]))
            elif kind == "is.workflow.actions.url":
                self.assertIn(command, branches)
                branches[command].append(("url", parameters["WFURLActionURL"]))
            elif kind == "is.workflow.actions.openurl":
                self.assertIn(command, branches)
                branches[command].append(("openurl", True))

        self.assertEqual(branches, {
            "on": [("hotspot", True)],
            "off": [("hotspot", False)],
            "restart": [("hotspot", False), ("delay", 1), ("hotspot", True)],
            "reconnect": [("cellular", False), ("delay", 3), ("cellular", True)],
            "developer_mode": [
                ("url", "prefs:root=Privacy&path=DeveloperModeController"),
                ("openurl", True),
            ],
        })
