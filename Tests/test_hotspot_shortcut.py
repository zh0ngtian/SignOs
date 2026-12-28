"""Verify that the packaged hotspot helper requests explicit states from Shortcuts."""

import plistlib
import unittest

from PersonalSigning.hotspot import build_workflow


class HotspotShortcutTests(unittest.TestCase):
    def test_each_command_requests_the_correct_hotspot_state(self):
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
                branches[command].append(("set", parameters["OnValue"]))
            elif kind == "is.workflow.actions.delay":
                self.assertIn(command, branches)
                branches[command].append(("delay", parameters["WFDelayTime"]))

        self.assertEqual(branches, {
            "on": [("set", True)],
            "off": [("set", False)],
            "restart": [("set", False), ("delay", 1), ("set", True)],
        })
