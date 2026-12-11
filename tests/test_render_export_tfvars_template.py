#!/usr/bin/env python3
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "render_export_tfvars_template.py"


class TemplateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.dir = Path(self.temp.name)
        self.base = self.dir / "base.tf"
        self.head = self.dir / "head.tf"
        self.tfvars = self.dir / "actual.auto.tfvars"
        self.template = self.dir / "template.auto.tfvars"
        self.summary = self.dir / "summary.md"
        self.summary.write_text("")
        self.head.write_text(
            '# variable "commented_out" {\n# }\n'
            'variable "existing_value" {\n  type = string\n}\n'
            'variable "new_value" {\n  type = string\n}\n'
            'variable "optional_value" {\n  type = string\n  default = "optional"\n}\n'
        )

    def tearDown(self):
        self.temp.cleanup()

    def run_script(self):
        return subprocess.run(
            [
                "python3", "-I", str(SCRIPT),
                "--base-file", str(self.base),
                "--head-file", str(self.head),
                "--tfvars-file", str(self.tfvars),
                "--template-file", str(self.template),
                "--summary-file", str(self.summary),
            ],
            text=True,
            capture_output=True,
            check=False,
        )

    def test_missing_new_value_fails_and_redacts_template(self):
        self.base.write_text('variable "existing_value" {\n  type = string\n}\n')
        self.tfvars.write_text('existing_value = "do-not-print-this-value"\n')
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("::warning title=New exported Terraform variable::new_value", result.stdout)
        self.assertIn("::error title=Missing exported Terraform values::new_value", result.stdout)
        template = self.template.read_text()
        self.assertIn('new_value = "REPLACE_ME"', template)
        self.assertNotIn("do-not-print-this-value", template)
        summary = self.summary.read_text()
        self.assertIn("push_env_secrets.sh --env qa", summary)
        self.assertIn("push_env_secrets.sh --env prod", summary)
        self.assertNotIn("commented_out", template)

    def test_all_required_values_pass_and_optional_value_is_not_required(self):
        self.base.write_text(self.head.read_text())
        self.tfvars.write_text('existing_value = "one"\nnew_value = "two"\n')
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("supplies every required exported variable", self.summary.read_text())

    def test_new_value_with_all_values_warns_without_failing(self):
        self.base.write_text('variable "existing_value" {\n  type = string\n}\n')
        self.tfvars.write_text('existing_value = "one"\nnew_value = "two"\n')
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("::warning", result.stdout)
        self.assertNotIn("::error", result.stdout)
        self.assertTrue(self.template.exists())


if __name__ == "__main__":
    unittest.main()
