/*
 * The DeckLink shim LivePresenter ships: livepresenter_decklink.h over Blackmagic's DeckLink API,
 * reached through DeckLinkAPIDispatch.cpp, which loads Desktop Video's framework only if it is
 * installed. With no Desktop Video it answers LP_DL_ERR_NO_DRIVER and with no card an empty list,
 * as fake.c does when it describes no cards.
 *
 * Build: scripts/decklink-shim.sh <out.dylib>
 */
#include <CoreFoundation/CoreFoundation.h>

#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <utility>
#include <vector>

#include "DeckLinkAPI.h"

extern "C" {
#include "livepresenter_decklink.h"
}

#define LP_EXPORT extern "C" __attribute__((visibility("default")))

namespace {

template <class T> class Ref {
  public:
    Ref() = default;
    explicit Ref(T *held) : held_(held) {}
    Ref(const Ref &other) : held_(other.held_) {
        if (held_ != nullptr) held_->AddRef();
    }
    Ref &operator=(Ref other) {
        std::swap(held_, other.held_);
        return *this;
    }
    ~Ref() { reset(); }
    T *get() const { return held_; }
    T *operator->() const { return held_; }
    explicit operator bool() const { return held_ != nullptr; }
    T **out() {
        reset();
        return &held_;
    }
    void reset() {
        if (held_ != nullptr) held_->Release();
        held_ = nullptr;
    }

  private:
    T *held_ = nullptr;
};

template <class T> Ref<T> query(IUnknown *from, REFIID iid) {
    Ref<T> found;
    if (from == nullptr || from->QueryInterface(iid, reinterpret_cast<void **>(found.out())) != S_OK) found.reset();
    return found;
}

const uint32_t ALL_CONNECTIONS = LP_DL_CONNECTION_SDI | LP_DL_CONNECTION_HDMI | LP_DL_CONNECTION_OPTICAL_SDI |
                                 LP_DL_CONNECTION_COMPONENT | LP_DL_CONNECTION_COMPOSITE | LP_DL_CONNECTION_SVIDEO;

const struct {
    uint32_t bit;
    BMDPixelFormat format;
} FORMATS[] = {
    {LP_DL_FORMAT_8BIT_YUV, bmdFormat8BitYUV},
    {LP_DL_FORMAT_10BIT_YUV, bmdFormat10BitYUV},
    {LP_DL_FORMAT_8BIT_BGRA, bmdFormat8BitBGRA},
    {LP_DL_FORMAT_10BIT_RGB, bmdFormat10BitRGB},
};

const uint32_t PROFILES[] = {LP_DL_PROFILE_ONE_FULL, LP_DL_PROFILE_ONE_HALF, LP_DL_PROFILE_TWO_FULL,
                             LP_DL_PROFILE_TWO_HALF, LP_DL_PROFILE_FOUR_HALF};

struct Device {
    Ref<IDeckLink> link;
    lp_dl_endpoint info;
};

struct Output {
    uint64_t id;
    Ref<IDeckLink> link;
    Ref<IDeckLinkOutput> output;
    Ref<IDeckLinkKeyer> keyer;
    Ref<IDeckLinkVideoConversion> conversion;
    Ref<IDeckLinkMutableVideoFrame> bgra;
    Ref<IDeckLinkMutableVideoFrame> converted;
    uint32_t width, height;
    uint64_t completed;
    bool sound = false;
    std::vector<int32_t> samples{};
    uint64_t checked = 0;
};

std::vector<Device> devices;
std::vector<lp_dl_mode> modes;
std::vector<lp_dl_profile> profiles;
std::vector<Output> outputs;

void copy_name(CFStringRef name, char *out) {
    memset(out, 0, LP_DL_NAME_BYTES);
    if (name == nullptr) return;
    CFIndex used = 0;
    CFStringGetBytes(name, CFRangeMake(0, CFStringGetLength(name)), kCFStringEncodingUTF8, 0, false,
                     reinterpret_cast<UInt8 *>(out), LP_DL_NAME_BYTES - 1, &used);
    CFRelease(name);
}

bool four_letters(uint32_t code) {
    for (int shift = 0; shift < 32; shift += 8) {
        char c = static_cast<char>(code >> shift);
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) return false;
    }
    return true;
}

int64_t int_or(IDeckLinkProfileAttributes *attributes, BMDDeckLinkAttributeID id, int64_t otherwise) {
    int64_t value = 0;
    return attributes->GetInt(id, &value) == S_OK ? value : otherwise;
}

bool flag(IDeckLinkProfileAttributes *attributes, BMDDeckLinkAttributeID id) {
    bool value = false;
    return attributes->GetFlag(id, &value) == S_OK && value;
}

uint32_t duplex(int64_t mode) {
    switch (mode) {
    case bmdDuplexFull: return LP_DL_DUPLEX_FULL;
    case bmdDuplexHalf: return LP_DL_DUPLEX_HALF;
    case bmdDuplexSimplex: return LP_DL_DUPLEX_SIMPLEX;
    default: return LP_DL_DUPLEX_INACTIVE;
    }
}

int32_t enumerate() {
    devices.clear();
    Ref<IDeckLinkIterator> iterator(CreateDeckLinkIteratorInstance());
    if (!iterator) return LP_DL_ERR_NO_DRIVER;
    Ref<IDeckLink> link;
    while (iterator->Next(link.out()) == S_OK && devices.size() < 256) {
        auto attributes = query<IDeckLinkProfileAttributes>(link.get(), IID_IDeckLinkProfileAttributes);
        auto output = query<IDeckLinkOutput>(link.get(), IID_IDeckLinkOutput);
        int64_t id = 0;
        // An input-only sub-device, or one the engine couldn't name again after a restart, is no output.
        if (!attributes || !output || attributes->GetInt(BMDDeckLinkPersistentID, &id) != S_OK) continue;
        uint32_t connections =
            static_cast<uint32_t>(int_or(attributes.get(), BMDDeckLinkVideoOutputConnections, 0)) & ALL_CONNECTIONS;
        if (connections == 0) continue;
        Device device{link, {}};
        lp_dl_endpoint &info = device.info;
        CFStringRef name = nullptr;
        copy_name(link->GetModelName(&name) == S_OK ? name : nullptr, info.model_name);
        name = nullptr;
        copy_name(link->GetDisplayName(&name) == S_OK ? name : nullptr, info.display_name);
        info.persistent_id = static_cast<uint64_t>(id);
        info.group_id = static_cast<uint64_t>(int_or(attributes.get(), BMDDeckLinkDeviceGroupID, id));
        info.sub_device_index = static_cast<uint32_t>(int_or(attributes.get(), BMDDeckLinkSubDeviceIndex, 0));
        info.sub_device_count = static_cast<uint32_t>(int_or(attributes.get(), BMDDeckLinkNumberOfSubDevices, 1));
        info.output_connections = connections;
        info.duplex = duplex(int_or(attributes.get(), BMDDeckLinkDuplex, bmdDuplexFull));
        info.keying = (flag(attributes.get(), BMDDeckLinkSupportsInternalKeying) ? LP_DL_KEYING_INTERNAL : 0) |
                      (flag(attributes.get(), BMDDeckLinkSupportsExternalKeying) ? LP_DL_KEYING_EXTERNAL : 0);
        devices.push_back(std::move(device));
    }
    return static_cast<int32_t>(devices.size());
}

int32_t find(uint64_t id, Device **out) {
    int32_t count = enumerate();
    if (count < 0) return count;
    for (Device &device : devices) {
        if (device.info.persistent_id == id) {
            *out = &device;
            return LP_DL_OK;
        }
    }
    return LP_DL_ERR_OUT_OF_RANGE;
}

bool supports(IDeckLinkOutput *output, uint32_t connection, BMDDisplayMode mode, BMDPixelFormat format,
              bool keying) {
    bool supported = false;
    BMDDisplayMode actual = 0;
    return output->DoesSupportVideoMode(connection, mode, format, bmdNoVideoOutputConversion,
                                        keying ? bmdSupportedVideoModeKeying : bmdSupportedVideoModeDefault,
                                        &actual, &supported) == S_OK &&
           supported;
}

Output *running(uint64_t id) {
    for (Output &output : outputs) {
        if (output.id == id) return &output;
    }
    return nullptr;
}

bool fill(IDeckLinkMutableVideoFrame *frame, const uint8_t *bgra, uint32_t width, uint32_t height,
          uint32_t row_bytes) {
    auto buffer = query<IDeckLinkVideoBuffer>(frame, IID_IDeckLinkVideoBuffer);
    void *bytes = nullptr;
    if (!buffer || buffer->StartAccess(bmdBufferAccessWrite) != S_OK) return false;
    bool ok = buffer->GetBytes(&bytes) == S_OK && bytes != nullptr;
    long stride = frame->GetRowBytes();
    for (uint32_t y = 0; ok && y < height; y++) {
        memcpy(static_cast<uint8_t *>(bytes) + static_cast<size_t>(y) * static_cast<size_t>(stride),
               bgra + static_cast<size_t>(y) * row_bytes, static_cast<size_t>(width) * 4);
    }
    buffer->EndAccess(bmdBufferAccessWrite);
    return ok;
}

int32_t show(Output &output, const uint8_t *bgra, uint32_t row_bytes) {
    if (!fill(output.bgra.get(), bgra, output.width, output.height, row_bytes)) return LP_DL_ERR_FAILED;
    IDeckLinkVideoFrame *frame = output.bgra.get();
    if (output.conversion) {
        if (output.conversion->ConvertFrame(output.bgra.get(), output.converted.get()) != S_OK) return LP_DL_ERR_FAILED;
        frame = output.converted.get();
    }
    if (output.output->DisplayVideoFrameSync(frame) != S_OK) return LP_DL_ERR_FAILED;
    output.completed++;
    return LP_DL_OK;
}

void stop(uint64_t id) {
    for (auto it = outputs.begin(); it != outputs.end(); ++it) {
        if (it->id != id) continue;
        if (it->keyer) it->keyer->Disable();
        if (it->sound) it->output->DisableAudioOutput();
        it->output->DisableVideoOutput();
        outputs.erase(it);
        return;
    }
}

class ProfileWait : public IDeckLinkProfileCallback {
  public:
    HRESULT ProfileChanging(IDeckLinkProfile *, bool) override { return S_OK; }
    HRESULT ProfileActivated(IDeckLinkProfile *) override {
        std::lock_guard<std::mutex> lock(mutex_);
        activated_ = true;
        changed_.notify_all();
        return S_OK;
    }
    HRESULT QueryInterface(REFIID iid, LPVOID *out) override {
        CFUUIDBytes unknown = CFUUIDGetUUIDBytes(IUnknownUUID);
        if (memcmp(&iid, &IID_IDeckLinkProfileCallback, sizeof iid) == 0 || memcmp(&iid, &unknown, sizeof iid) == 0) {
            AddRef();
            *out = this;
            return S_OK;
        }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    ULONG AddRef() override {
        std::lock_guard<std::mutex> lock(mutex_);
        return ++references_;
    }
    ULONG Release() override {
        ULONG left;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            left = --references_;
        }
        if (left == 0) delete this;
        return left;
    }
    bool wait(std::chrono::seconds limit) {
        std::unique_lock<std::mutex> lock(mutex_);
        return changed_.wait_for(lock, limit, [this] { return activated_; });
    }

  private:
    virtual ~ProfileWait() = default;
    std::mutex mutex_;
    std::condition_variable changed_;
    bool activated_ = false;
    ULONG references_ = 1;
};

Ref<IDeckLinkProfileManager> manager(uint64_t group, int32_t *error) {
    *error = enumerate();
    if (*error < 0) return {};
    *error = LP_DL_ERR_OUT_OF_RANGE;
    for (Device &device : devices) {
        if (device.info.group_id != group) continue;
        *error = LP_DL_OK;
        return query<IDeckLinkProfileManager>(device.link.get(), IID_IDeckLinkProfileManager);
    }
    return {};
}

bool known_profile(int64_t id) {
    for (uint32_t profile : PROFILES) {
        if (profile == id) return true;
    }
    return false;
}

template <class F> int32_t guarded(F body) {
    try {
        return body();
    } catch (...) {
        return LP_DL_ERR_FAILED;
    }
}

}  // namespace

LP_EXPORT uint32_t lp_dl_abi_version(void) { return LP_DL_ABI_VERSION; }

LP_EXPORT int32_t lp_dl_endpoint_count(void) {
    return guarded([] { return enumerate(); });
}

LP_EXPORT int32_t lp_dl_endpoint_get(uint32_t index, lp_dl_endpoint *out) {
    if (out == nullptr || index >= devices.size()) return LP_DL_ERR_OUT_OF_RANGE;
    *out = devices[index].info;
    return LP_DL_OK;
}

LP_EXPORT int32_t lp_dl_mode_count(uint64_t persistent_id) {
    return guarded([&] {
        modes.clear();
        Device *device = nullptr;
        int32_t found = find(persistent_id, &device);
        if (found != LP_DL_OK) return found;
        auto output = query<IDeckLinkOutput>(device->link.get(), IID_IDeckLinkOutput);
        Ref<IDeckLinkDisplayModeIterator> iterator;
        if (!output || output->GetDisplayModeIterator(iterator.out()) != S_OK) return LP_DL_ERR_FAILED;
        Ref<IDeckLinkDisplayMode> mode;
        while (iterator->Next(mode.out()) == S_OK && modes.size() < 256) {
            BMDDisplayMode code = mode->GetDisplayMode();
            // bmdModePAL is 'pal ', and the engine refuses a list holding a code that isn't four letters.
            if (!four_letters(code)) continue;
            lp_dl_mode out{};
            CFStringRef name = nullptr;
            copy_name(mode->GetName(&name) == S_OK ? name : nullptr, out.name);
            out.display_mode = code;
            out.width = static_cast<uint32_t>(mode->GetWidth());
            out.height = static_cast<uint32_t>(mode->GetHeight());
            BMDFieldDominance field = mode->GetFieldDominance();
            out.flags = field == bmdLowerFieldFirst || field == bmdUpperFieldFirst ? LP_DL_MODE_INTERLACED : 0;
            if (mode->GetFrameRate(&out.frame_duration, &out.time_scale) != S_OK) continue;
            for (uint32_t connection = 1; connection <= LP_DL_CONNECTION_SVIDEO; connection <<= 1) {
                if ((device->info.output_connections & connection) == 0) continue;
                for (const auto &format : FORMATS) {
                    if (!supports(output.get(), connection, code, format.format, false)) continue;
                    out.connections |= connection;
                    out.pixel_formats |= format.bit;
                }
            }
            if (out.connections != 0) modes.push_back(out);
        }
        return static_cast<int32_t>(modes.size());
    });
}

LP_EXPORT int32_t lp_dl_mode_get(uint32_t index, lp_dl_mode *out) {
    if (out == nullptr || index >= modes.size()) return LP_DL_ERR_OUT_OF_RANGE;
    *out = modes[index];
    return LP_DL_OK;
}

LP_EXPORT int32_t lp_dl_output_start(uint64_t persistent_id, uint32_t connection, uint32_t display_mode,
                                     uint32_t pixel_format, uint32_t keying) {
    return guarded([&] {
        Device *device = nullptr;
        int32_t found = find(persistent_id, &device);
        if (found != LP_DL_OK) return found;
        BMDPixelFormat format = 0;
        for (const auto &known : FORMATS) {
            if (known.bit == pixel_format) format = known.format;
        }
        if (format == 0 || connection == 0 || (connection & (connection - 1)) != 0 ||
            (connection & device->info.output_connections) == 0) {
            return LP_DL_ERR_UNSUPPORTED;
        }
        if ((keying & (keying - 1)) != 0 || (keying & ~device->info.keying) != 0 ||
            (keying != 0 && format != bmdFormat8BitBGRA)) {
            return LP_DL_ERR_UNSUPPORTED;
        }
        stop(persistent_id);
        Output started{persistent_id, device->link, query<IDeckLinkOutput>(device->link.get(), IID_IDeckLinkOutput),
                       {}, {}, {}, {}, 0, 0, 0};
        Ref<IDeckLinkDisplayMode> mode;
        if (!started.output || started.output->GetDisplayMode(display_mode, mode.out()) != S_OK ||
            !supports(started.output.get(), connection, display_mode, format, keying != 0)) {
            return LP_DL_ERR_UNSUPPORTED;
        }
        started.width = static_cast<uint32_t>(mode->GetWidth());
        started.height = static_cast<uint32_t>(mode->GetHeight());
        int32_t width = static_cast<int32_t>(started.width), height = static_cast<int32_t>(started.height);
        if (started.output->CreateVideoFrame(width, height, width * 4, bmdFormat8BitBGRA, bmdFrameFlagDefault,
                                             started.bgra.out()) != S_OK) {
            return LP_DL_ERR_FAILED;
        }
        if (format != bmdFormat8BitBGRA) {
            int32_t row_bytes = 0;
            started.conversion = Ref<IDeckLinkVideoConversion>(CreateVideoConversionInstance());
            if (!started.conversion || started.output->RowBytesForPixelFormat(format, width, &row_bytes) != S_OK ||
                started.output->CreateVideoFrame(width, height, row_bytes, format, bmdFrameFlagDefault,
                                                 started.converted.out()) != S_OK) {
                return LP_DL_ERR_FAILED;
            }
        }
        if (started.output->EnableVideoOutput(display_mode, bmdVideoOutputFlagDefault) != S_OK) return LP_DL_ERR_FAILED;
        started.sound = started.output->EnableAudioOutput(bmdAudioSampleRate48kHz, bmdAudioSampleType32bitInteger, 2,
                                                          bmdAudioOutputStreamContinuous) == S_OK;
        outputs.push_back(started);
        Output &output = outputs.back();
        if (keying != 0) {
            output.keyer = query<IDeckLinkKeyer>(device->link.get(), IID_IDeckLinkKeyer);
            if (!output.keyer || output.keyer->Enable(keying == LP_DL_KEYING_EXTERNAL) != S_OK ||
                output.keyer->SetLevel(255) != S_OK) {
                stop(persistent_id);
                return LP_DL_ERR_FAILED;
            }
        }
        std::vector<uint8_t> clear(static_cast<size_t>(output.width) * output.height * 4, 0);
        int32_t shown = show(output, clear.data(), output.width * 4);
        output.completed = 0;
        if (shown != LP_DL_OK) stop(persistent_id);
        return shown;
    });
}

LP_EXPORT int32_t lp_dl_output_frame(uint64_t persistent_id, const uint8_t *bgra, uint32_t width, uint32_t height,
                                     uint32_t row_bytes) {
    return guarded([&] {
        Output *output = running(persistent_id);
        if (output == nullptr || bgra == nullptr) return LP_DL_ERR_FAILED;
        if (width != output->width || height != output->height || row_bytes / 4 < width) return LP_DL_ERR_UNSUPPORTED;
        return show(*output, bgra, row_bytes);
    });
}

LP_EXPORT int32_t lp_dl_output_sound(uint64_t persistent_id, const float *stereo, uint32_t frames) {
    return guarded([&] {
        Output *output = running(persistent_id);
        if (output == nullptr || stereo == nullptr) return LP_DL_ERR_FAILED;
        if (!output->sound) return LP_DL_ERR_UNSUPPORTED;
        output->samples.resize(static_cast<size_t>(frames) * 2);
        for (size_t n = 0; n < output->samples.size(); n++) {
            float level = std::fmax(-1.0f, std::fmin(1.0f, stereo[n]));
            output->samples[n] = static_cast<int32_t>(static_cast<double>(level) * 2147483647.0);
        }
        uint32_t written = 0;
        if (output->output->WriteAudioSamplesSync(output->samples.data(), frames, &written) != S_OK) {
            return LP_DL_ERR_FAILED;
        }
        return LP_DL_OK;
    });
}

LP_EXPORT int32_t lp_dl_output_stop(uint64_t persistent_id) {
    return guarded([&] {
        stop(persistent_id);
        return LP_DL_OK;
    });
}

LP_EXPORT int32_t lp_dl_profile_count(uint64_t group_id) {
    return guarded([&] {
        profiles.clear();
        int32_t error = LP_DL_OK;
        auto profiles_of = manager(group_id, &error);
        if (error != LP_DL_OK) return error;
        Ref<IDeckLinkProfileIterator> iterator;
        if (!profiles_of || profiles_of->GetProfiles(iterator.out()) != S_OK) return 0;
        Ref<IDeckLinkProfile> profile;
        while (iterator->Next(profile.out()) == S_OK && profiles.size() < 16) {
            auto attributes = query<IDeckLinkProfileAttributes>(profile.get(), IID_IDeckLinkProfileAttributes);
            int64_t id = 0;
            bool active = false;
            if (!attributes || attributes->GetInt(BMDDeckLinkProfileID, &id) != S_OK || !known_profile(id)) continue;
            if (profile->IsActive(&active) != S_OK) active = false;
            profiles.push_back({static_cast<uint32_t>(id), active ? 1u : 0u});
        }
        return static_cast<int32_t>(profiles.size());
    });
}

LP_EXPORT int32_t lp_dl_profile_get(uint32_t index, lp_dl_profile *out) {
    if (out == nullptr || index >= profiles.size()) return LP_DL_ERR_OUT_OF_RANGE;
    *out = profiles[index];
    return LP_DL_OK;
}

LP_EXPORT int32_t lp_dl_profile_activate(uint64_t group_id, uint32_t profile_id) {
    return guarded([&] {
        int32_t found = enumerate();
        if (found < 0) return found;
        found = LP_DL_ERR_OUT_OF_RANGE;
        // A profile changes only the sub-devices on the same connectors, so each pair of a Duo 2 or Quad 2
        // takes its own.
        for (Device &device : devices) {
            if (device.info.group_id != group_id) continue;
            if (found == LP_DL_ERR_OUT_OF_RANGE) found = LP_DL_ERR_UNSUPPORTED;
            auto profiles_of = query<IDeckLinkProfileManager>(device.link.get(), IID_IDeckLinkProfileManager);
            Ref<IDeckLinkProfile> profile;
            if (!known_profile(profile_id) || !profiles_of ||
                profiles_of->GetProfile(profile_id, profile.out()) != S_OK) {
                continue;
            }
            found = LP_DL_OK;
            bool active = false;
            if (profile->IsActive(&active) == S_OK && active) continue;
            ProfileWait *waiting = new ProfileWait();
            bool changed = profiles_of->SetCallback(waiting) == S_OK && profile->SetActive() == S_OK &&
                           (waiting->wait(std::chrono::seconds(10)) ||
                            (profile->IsActive(&active) == S_OK && active));
            profiles_of->SetCallback(nullptr);
            waiting->Release();
            if (!changed) return LP_DL_ERR_FAILED;
        }
        return found;
    });
}

LP_EXPORT int32_t lp_dl_output_health(uint64_t persistent_id, lp_dl_health *out) {
    return guarded([&] {
        Output *output = running(persistent_id);
        if (output == nullptr || out == nullptr) return LP_DL_ERR_FAILED;
        // A card that is gone only says so when it is handed a frame, so one that got none since the last
        // reading is handed the frame it holds again.
        IDeckLinkVideoFrame *held = output->conversion ? output->converted.get() : output->bgra.get();
        if (output->completed > 0 && output->checked == output->completed &&
            output->output->DisplayVideoFrameSync(held) != S_OK) {
            return LP_DL_ERR_FAILED;
        }
        output->checked = output->completed;
        memset(out, 0, sizeof *out);
        // DisplayVideoFrameSync reports no completions, so a frame it accepted counts as shown on time,
        // and the card never says which frames were late or dropped.
        out->completed = output->completed;
        out->late = LP_DL_FRAMES_UNKNOWN;
        out->dropped = LP_DL_FRAMES_UNKNOWN;
        auto attributes = query<IDeckLinkProfileAttributes>(output->link.get(), IID_IDeckLinkProfileAttributes);
        if (!attributes || !flag(attributes.get(), BMDDeckLinkHasReferenceInput)) {
            out->reference = LP_DL_REFERENCE_UNSUPPORTED;
            return LP_DL_OK;
        }
        auto status = query<IDeckLinkStatus>(output->link.get(), IID_IDeckLinkStatus);
        bool locked = false;
        int64_t mode = 0;
        bool signal = status && status->GetInt(bmdDeckLinkStatusReferenceSignalMode, &mode) == S_OK &&
                      four_letters(static_cast<uint32_t>(mode)) && mode != bmdModeUnknown;
        if (signal && status->GetFlag(bmdDeckLinkStatusReferenceSignalLocked, &locked) == S_OK && locked) {
            out->reference = LP_DL_REFERENCE_LOCKED;
            out->reference_mode = static_cast<uint32_t>(mode);
        } else {
            out->reference = signal ? LP_DL_REFERENCE_UNLOCKED : LP_DL_REFERENCE_NONE;
        }
        return LP_DL_OK;
    });
}
