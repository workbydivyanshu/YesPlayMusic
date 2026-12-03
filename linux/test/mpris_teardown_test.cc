// Regression test for issue #2622: tearing down the MPRIS media session must
// not crash. v3.1.0 passed the boxed GDBusNodeInfo to g_object_unref, which
// reads its atomic ref_count as a class pointer and segfaults on teardown;
// every application quit crashed once the window was gone.
//
// Clean-room adaptation: the upstream test links the Flutter embedder and the
// real MprisMediaSession. This standalone variant reproduces the same boxed-type
// teardown with glib/gio only, so it builds without the Flutter SDK cache. Run
// it under dbus-run-session so a session bus is available, matching the real
// InitializeBus path.

#include <gio/gio.h>
#include <glib.h>

#include <cassert>
#include <cstdio>

namespace {

constexpr char kNodeXml[] =
    "<node>"
    "  <interface name=\"org.mpris.MediaPlayer2\">"
    "    <method name=\"Raise\"/>"
    "    <property name=\"PlaybackStatus\" type=\"s\" access=\"read\"/>"
    "  </interface>"
    "</node>";

}  // namespace

int main() {
  g_autoptr(GError) error = nullptr;

  GDBusConnection* connection =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  assert(connection != nullptr);  // dbus-run-session provides a session bus
  g_print("session-bus=%s\n", g_dbus_connection_get_unique_name(connection));

  GDBusNodeInfo* node_info = g_dbus_node_info_new_for_xml(kNodeXml, &error);
  assert(node_info != nullptr);

  // Mirror MprisMediaSession::~MprisMediaSession: node_info_ is a boxed type,
  // so it must be released with g_dbus_node_info_unref, not g_object_unref.
  g_clear_pointer(&node_info, g_dbus_node_info_unref);
  assert(node_info == nullptr);

  g_object_unref(connection);
  std::puts("mpris_teardown_test: survived");
  return 0;
}
