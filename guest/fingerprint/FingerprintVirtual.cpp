/*
 * C17VM virtual fingerprint HAL (skeleton).
 *
 * ColorOS binds vendor.oplus.hardware.biometrics.fingerprint@2.1, which is a
 * HIDL interface. This service implements that interface and drives a purely
 * virtual sensor: it never reads real biometric data.
 *
 * Sensor events arrive from the host over the c17vm.events virtio-serial port
 * and are materialised by c17vm-bridge as files:
 *     /data/c17vm/finger/event   one of: touch, wrong, cancel
 *
 * This file is a skeleton. It is written against the HIDL 2.1 interface and
 * must be built inside an Android 17 tree (the generated headers and the
 * interface version are supplied by that tree). It has not been compiled or
 * run in this repository; see docs/FINGERPRINT.md.
 */
#define LOG_TAG "C17VMFingerprint"

#include <android/log.h>
#include <android/hardware/biometrics/fingerprint/2.1/IBiometricsFingerprint.h>
#include <android/hardware/biometrics/fingerprint/2.1/types.h>
#include <hidl/HidlSupport.h>
#include <hidl/LegacySupport.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <thread>

namespace android {
namespace hardware {
namespace biometrics {
namespace fingerprint {
namespace V2_1 {
namespace implementation {

using ::android::hardware::hidl_vec;
using ::android::hardware::Return;
using ::android::hardware::Void;
using ::android::hardware::biometrics::fingerprint::V2_1::IBiometricsFingerprint;
using ::android::hardware::biometrics::fingerprint::V2_1::IBiometricsFingerprintClientCallback;
using ::android::sp;

namespace {

constexpr uint64_t kDeviceId = 0xC17;
constexpr uint32_t kVirtualFingerId = 1;
constexpr const char* kEventPath = "/data/c17vm/finger/event";

std::string readFile(const char* path) {
    FILE* f = fopen(path, "re");
    if (!f) return {};
    char buf[64] = {};
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    std::string out(buf, n);
    while (!out.empty() && (out.back() == '\n' || out.back() == '\r')) out.pop_back();
    return out;
}

}  // namespace

class FingerprintVirtual : public IBiometricsFingerprint {
  public:
    FingerprintVirtual() { worker_ = std::thread(&FingerprintVirtual::poll, this); }
    ~FingerprintVirtual() override {
        running_ = false;
        if (worker_.joinable()) worker_.join();
    }

    Return<uint64_t> preEnroll() override { return 0; }
    Return<int32_t> postEnroll() override { return 0; }
    Return<uint64_t> getAuthenticatorId() override { return 1; }

    Return<int32_t> cancel() override {
        std::lock_guard<std::mutex> lock(mu_);
        enrolling_ = false;
        authenticating_ = false;
        return 0;
    }

    Return<uint32_t> enumerate() override {
        std::lock_guard<std::mutex> lock(mu_);
        uint32_t remaining = fingers_.size();
        for (uint32_t id : fingers_) {
            if (callback_) callback_->onEnumerate(kDeviceId, id, 0, --remaining);
        }
        return 0;
    }

    Return<int32_t> remove(uint32_t /*gid*/, uint32_t fid) override {
        std::lock_guard<std::mutex> lock(mu_);
        fingers_.erase(fid);
        return 0;
    }

    Return<int32_t> setActiveGroup(uint32_t /*gid*/, const hidl_string& /*path*/) override {
        return 0;
    }

    Return<int32_t> setNotify(const sp<IBiometricsFingerprintClientCallback>& callback) override {
        std::lock_guard<std::mutex> lock(mu_);
        callback_ = callback;
        return 0;
    }

    Return<int32_t> authenticate(uint64_t /*operationId*/, uint32_t /*gid*/) override {
        std::lock_guard<std::mutex> lock(mu_);
        authenticating_ = true;
        enrolling_ = false;
        return 0;
    }

    Return<int32_t> enroll(const hidl_array<uint8_t, 69>& /*hat*/, uint32_t /*gid*/,
                           uint32_t /*timeoutSec*/) override {
        std::lock_guard<std::mutex> lock(mu_);
        enrolling_ = true;
        authenticating_ = false;
        return 0;
    }

  private:
    void poll() {
        std::string last;
        while (running_) {
            std::string event = readFile(kEventPath);
            if (!event.empty() && event != last) {
                last = event;
                dispatch(event);
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(80));
        }
    }

    void dispatch(const std::string& event) {
        std::lock_guard<std::mutex> lock(mu_);
        if (!callback_) return;

        if (event == "cancel") {
            enrolling_ = false;
            authenticating_ = false;
            return;
        }

        if (event == "touch") {
            callback_->onAcquired(kDeviceId, FingerprintAcquiredInfo::ACQUIRED_GOOD, 0);
            if (enrolling_) {
                fingers_.insert(kVirtualFingerId);
                callback_->onEnrollResult(kDeviceId, kVirtualFingerId, 0, 0);
                enrolling_ = false;
            } else if (authenticating_) {
                std::vector<uint8_t> token(69, 0x17);
                callback_->onAuthenticated(kDeviceId, kVirtualFingerId, 0,
                                           hidl_vec<uint8_t>(token));
                authenticating_ = false;
            }
            return;
        }

        if (event == "wrong") {
            callback_->onAcquired(kDeviceId, FingerprintAcquiredInfo::ACQUIRED_NOT_RECOGNIZED, 0);
            if (authenticating_) {
                // fingerId 0 means "not recognised" in the 2.1 callback.
                callback_->onAuthenticated(kDeviceId, 0, 0, hidl_vec<uint8_t>());
                authenticating_ = false;
            }
            return;
        }
    }

    std::mutex mu_;
    std::set<uint32_t> fingers_;
    sp<IBiometricsFingerprintClientCallback> callback_;
    std::atomic<bool> running_{true};
    std::thread worker_;
    bool enrolling_ = false;
    bool authenticating_ = false;
};

}  // namespace implementation
}  // namespace V2_1
}  // namespace fingerprint
}  // namespace biometrics
}  // namespace hardware
}  // namespace android

int main() {
    using namespace android::hardware::biometrics::fingerprint::V2_1::implementation;
    android::sp<FingerprintVirtual> service = new FingerprintVirtual();
    return android::hardware::registerPassthroughServiceImplementation<FingerprintVirtual>() ==
                   android::OK
               ? 0
               : 1;
}
