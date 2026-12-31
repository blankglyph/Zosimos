"""Check classification of the render jobs before the factory wait."""
import struct
import unittest

from test_input_selection import Inconclusive
from test_window_recovery import controller_job


def packet(epoch, revision, tail=0):
    return struct.pack("<QQ487xB", epoch, revision, tail)


class ControllerTests(unittest.TestCase):
    def test_matching_job(self):
        self.assertEqual(controller_job(packet(1,34), packet(1,34)), (1,34))

    def test_replacement_before_observation(self):
        for revision in (32,37):
            with self.assertRaisesRegex(Inconclusive, "submitted .*mapped"):
                controller_job(packet(1,revision), packet(2,1))

    def test_another_revision(self):
        with self.assertRaises(Inconclusive):
            controller_job(packet(1,34), packet(1,35))

    def test_wrong_contents_still_fail(self):
        for other in (packet(1,34,1), packet(1,34)[:-1]):
            with self.assertRaises(AssertionError) as failure:
                controller_job(packet(1,34), other)
            self.assertNotIsInstance(failure.exception, Inconclusive)


if __name__ == "__main__":
    unittest.main()
