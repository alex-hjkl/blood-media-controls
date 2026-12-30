"""A broken bus must release the waiting application, including on startup."""
import os
import subprocess as sp

daemon = sp.Popen(["dbus-daemon", "--session", "--nofork", "--print-address=1"],
                  stdout=sp.PIPE, text=True)
try:
    address = daemon.stdout.readline().strip()
    assert address.startswith("unix:")
    env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=address, MEDIA_ID="disconnect")
    child = sp.Popen(["build/demo"], env=env)
    try:
        sp.run(["gdbus", "wait", "--session", "--timeout", "5",
                "org.mpris.MediaPlayer2.disconnect"], env=env, check=True)
        daemon.terminate()
        daemon.wait(timeout=3)
        assert child.wait(timeout=3) == 1
        assert sp.run(["build/demo"], env=env, timeout=6).returncode == 1
    finally:
        if child.poll() is None:
            child.kill()
        child.wait()
finally:
    if daemon.poll() is None:
        daemon.kill()
    daemon.wait()
