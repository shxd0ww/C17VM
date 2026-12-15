/*
 * OPPO camera provider shim (skeleton).
 *
 * ColorOS's camera stack (oplus-services.jar, com.oplus.camera.unit.sdk)
 * expects an OPPO camera provider. C17VM does not reimplement OPPO's pipeline;
 * this shim maps the OPPO provider instance name to the AOSP virtual camera
 * provider instance ("virtual") so Camera2 clients can discover the two
 * virtual cameras configured in camera_config.xml.
 *
 * This is a skeleton. The forwarding requires the AIDL provider interface
 * generated in an Android 17 tree, so it is not compiled here. It has not been
 * run. See docs/CAMERA.md.
 */
#define LOG_TAG "C17VMCamera"

#include <android/log.h>
#include <string>

namespace {

constexpr const char* kVirtualProvider = "android.hardware.camera.provider.ICameraProvider/virtual/0";
constexpr const char* kOppoProperty = "persist.vendor.camera.provider.instance";
constexpr const char* kDefaultOppoInstance = "oplus";

// The Android camera service discovers providers by instance name. Registering
// the OPPO instance as an alias of the virtual provider is done by exposing the
// same provider under both names.
//
// TODO(android17): include the generated ICameraProvider AIDL headers and
// implement forwardToVirtual() using AServiceManager::addService with the OPPO
// instance name, delegating every call to the provider registered under
// kVirtualProvider.

int forwardToVirtual(const std::string& oppoInstance) {
    __android_log_print(ANDROID_LOG_INFO, LOG_TAG,
                        "mapping provider '%s' -> virtual", oppoInstance.c_str());
    // TODO: real AIDL forwarding.
    return 0;
}

}  // namespace

int main() {
    std::string instance = kDefaultOppoInstance;
    // In the real build, read kOppoProperty here.
    if (forwardToVirtual(instance) != 0) {
        __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, "failed to map provider");
        return 1;
    }
    // Keep the process alive as a binder service would.
    for (;;) pause();
    return 0;
}
