#include "ID3TagWriterBridge.h"

#include <taglib/apefile.h>
#include <taglib/apetag.h>
#include <taglib/aifffile.h>
#include <taglib/attachedpictureframe.h>
#include <taglib/commentsframe.h>
#include <taglib/dsdifffile.h>
#include <taglib/dsffile.h>
#include <taglib/fileref.h>
#include <taglib/flacfile.h>
#include <taglib/flacpicture.h>
#include <taglib/xiphcomment.h>
#include <taglib/id3v2header.h>
#include <taglib/id3v2tag.h>
#include <taglib/id3v1tag.h>
#include <taglib/mpegfile.h>
#include <taglib/mpegproperties.h>
#include <taglib/mp4file.h>
#include <taglib/mp4tag.h>
#include <taglib/mpcfile.h>
#include <taglib/oggflacfile.h>
#include <taglib/opusfile.h>
#include <taglib/speexfile.h>
#include <taglib/textidentificationframe.h>
#include <taglib/tfilestream.h>
#include <taglib/tpropertymap.h>
#include <taglib/trueaudiofile.h>
#include <taglib/unsynchronizedlyricsframe.h>
#include <taglib/vorbisfile.h>
#include <taglib/wavfile.h>
#include <taglib/wavpackfile.h>

#include <array>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <exception>
#include <limits>
#include <optional>
#include <stdexcept>
#include <string>
#include <type_traits>

namespace {

using TagLib::ByteVector;
using TagLib::String;
using TagLib::ID3v2::CommentsFrame;
using TagLib::ID3v2::Tag;
using TagLib::ID3v2::TextIdentificationFrame;

constexpr size_t kFieldCount =
    static_cast<size_t>(PTID3MetadataFieldEmbeddedArtwork) + 1;

void setError(
    char *buffer,
    size_t capacity,
    const std::string &message
)
{
    if(buffer == nullptr || capacity == 0) {
        return;
    }
    std::snprintf(buffer, capacity, "%s", message.c_str());
}

bool hasAudioProperties(const TagLib::File &file)
{
    return file.isValid() && file.audioProperties() != nullptr;
}

template <typename FileType>
bool containerIsSupported(const char *path)
{
    TagLib::FileStream stream(path, true);
    return stream.isOpen() && FileType::isSupported(&stream);
}

PTID3ContainerKind probeContainer(const char *path)
{
    if(path == nullptr || path[0] == '\0') {
        return PTID3ContainerKindNone;
    }

    try {
        if(!containerIsSupported<TagLib::MPEG::File>(path)) {
            throw std::runtime_error("Not MPEG");
        }
        TagLib::MPEG::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        const auto *properties = file.audioProperties();
        if(file.isValid() && properties != nullptr &&
           properties->layer() == 3 && !properties->isADTS()) {
            return PTID3ContainerKindMPEG;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::RIFF::WAV::File>(path)) {
            throw std::runtime_error("Not WAVE");
        }
        TagLib::RIFF::WAV::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return PTID3ContainerKindWAVE;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::RIFF::AIFF::File>(path)) {
            throw std::runtime_error("Not AIFF");
        }
        TagLib::RIFF::AIFF::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return PTID3ContainerKindAIFF;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::TrueAudio::File>(path)) {
            throw std::runtime_error("Not TrueAudio");
        }
        TagLib::TrueAudio::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return PTID3ContainerKindTrueAudio;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::DSF::File>(path)) {
            throw std::runtime_error("Not DSF");
        }
        TagLib::DSF::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return PTID3ContainerKindUnsafeID3Carrier;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::DSDIFF::File>(path)) {
            throw std::runtime_error("Not DSDIFF");
        }
        TagLib::DSDIFF::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return PTID3ContainerKindUnsafeID3Carrier;
        }
    } catch(const std::exception &) {
    }

    try {
        if(!containerIsSupported<TagLib::FLAC::File>(path)) {
            throw std::runtime_error("Not FLAC");
        }
        TagLib::FLAC::File file(
            path,
            true,
            TagLib::AudioProperties::Fast
        );
        if(hasAudioProperties(file)) {
            return file.hasID3v2Tag()
                ? PTID3ContainerKindUnsafeID3Carrier
                : PTID3ContainerKindFLAC;
        }
    } catch(const std::exception &) {
    }

    try {
        if(containerIsSupported<TagLib::MP4::File>(path)) {
            return PTID3ContainerKindMP4;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::Ogg::Vorbis::File>(path)) {
            return PTID3ContainerKindVorbis;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::Ogg::FLAC::File>(path)) {
            return PTID3ContainerKindOggFLAC;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::Ogg::Opus::File>(path)) {
            return PTID3ContainerKindOpus;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::Ogg::Speex::File>(path)) {
            return PTID3ContainerKindSpeex;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::APE::File>(path)) {
            return PTID3ContainerKindAPE;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::MPC::File>(path)) {
            return PTID3ContainerKindMPC;
        }
    } catch(const std::exception &) {
    }
    try {
        if(containerIsSupported<TagLib::WavPack::File>(path)) {
            return PTID3ContainerKindWavPack;
        }
    } catch(const std::exception &) {
    }

    return PTID3ContainerKindNone;
}

bool validField(PTID3MetadataField field)
{
    return field >= PTID3MetadataFieldTitle &&
           field <= PTID3MetadataFieldEmbeddedArtwork;
}

bool validateOperations(
    const PTID3MetadataOperation *operations,
    size_t operationCount,
    std::string &error
)
{
    if(operationCount > 0 && operations == nullptr) {
        error = "Metadata operations are missing.";
        return false;
    }

    std::array<bool, kFieldCount> seen {};
    for(size_t index = 0; index < operationCount; ++index) {
        const auto &operation = operations[index];
        if(!validField(operation.field)) {
            error = "A metadata operation has an invalid field.";
            return false;
        }
        if(operation.action != PTID3PatchActionSet &&
           operation.action != PTID3PatchActionRemove) {
            error = "A metadata operation has an invalid action.";
            return false;
        }
        if(operation.action == PTID3PatchActionSet &&
           operation.value == nullptr) {
            error = "A set metadata operation has no value.";
            return false;
        }

        if(operation.field == PTID3MetadataFieldEmbeddedArtwork &&
           operation.action == PTID3PatchActionSet &&
           (operation.data == nullptr || operation.dataSize == 0 ||
            operation.dataSize > std::numeric_limits<unsigned int>::max())) {
            error = "An artwork operation has no valid image data.";
            return false;
        }
        const auto fieldIndex = static_cast<size_t>(operation.field);
        if(seen[fieldIndex]) {
            error = "A metadata field was supplied more than once.";
            return false;
        }
        seen[fieldIndex] = true;
    }
    return true;
}

const PTID3MetadataOperation *findOperation(
    PTID3MetadataField field,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    for(size_t index = 0; index < operationCount; ++index) {
        if(operations[index].field == field) {
            return operations + index;
        }
    }
    return nullptr;
}

ByteVector frameIDForField(PTID3MetadataField field)
{
    switch(field) {
    case PTID3MetadataFieldTitle: return ByteVector("TIT2");
    case PTID3MetadataFieldArtist: return ByteVector("TPE1");
    case PTID3MetadataFieldAlbum: return ByteVector("TALB");
    case PTID3MetadataFieldAlbumArtist: return ByteVector("TPE2");
    case PTID3MetadataFieldComposer: return ByteVector("TCOM");
    case PTID3MetadataFieldGenre: return ByteVector("TCON");
    case PTID3MetadataFieldReleaseDate: return ByteVector("TDRC");
    case PTID3MetadataFieldBPM: return ByteVector("TBPM");
    default: return ByteVector();
    }
}

void replaceTextFrame(
    Tag *tag,
    const ByteVector &frameID,
    const PTID3MetadataOperation &operation
)
{
    tag->removeFrames(frameID);
    if(operation.action == PTID3PatchActionRemove) {
        return;
    }

    auto *frame = new TextIdentificationFrame(frameID, String::UTF8);
    frame->setText(String(operation.value, String::UTF8));
    tag->addFrame(frame);
}

struct NumberPair {
    std::optional<std::string> number;
    std::optional<std::string> total;
};

std::optional<std::string> nonempty(std::string value)
{
    if(value.empty()) {
        return std::nullopt;
    }
    return value;
}

NumberPair readNumberPair(Tag *tag, const ByteVector &frameID)
{
    const auto frames = tag->frameList(frameID);
    if(frames.isEmpty()) {
        return {};
    }

    const auto *frame =
        dynamic_cast<const TextIdentificationFrame *>(frames.front());
    if(frame == nullptr) {
        return {};
    }

    const std::string text = frame->toString().to8Bit(true);
    const auto slash = text.find('/');
    if(slash == std::string::npos) {
        return {nonempty(text), std::nullopt};
    }
    return {
        nonempty(text.substr(0, slash)),
        nonempty(text.substr(slash + 1))
    };
}

void applyNumberComponent(
    std::optional<std::string> &component,
    const PTID3MetadataOperation *operation
)
{
    if(operation == nullptr) {
        return;
    }
    if(operation->action == PTID3PatchActionRemove) {
        component = std::nullopt;
    } else {
        component = std::string(operation->value);
    }
}

void replaceNumberPair(
    Tag *tag,
    const ByteVector &frameID,
    const PTID3MetadataOperation *numberOperation,
    const PTID3MetadataOperation *totalOperation
)
{
    if(numberOperation == nullptr && totalOperation == nullptr) {
        return;
    }

    auto pair = readNumberPair(tag, frameID);
    applyNumberComponent(pair.number, numberOperation);
    applyNumberComponent(pair.total, totalOperation);
    tag->removeFrames(frameID);

    if(!pair.number.has_value() && !pair.total.has_value()) {
        return;
    }

    std::string value = pair.number.value_or("");
    if(pair.total.has_value()) {
        value += "/";
        value += *pair.total;
    }

    auto *frame = new TextIdentificationFrame(frameID, String::UTF8);
    frame->setText(String(value, String::UTF8));
    tag->addFrame(frame);
}

void replaceCompilation(
    Tag *tag,
    const PTID3MetadataOperation *operation
)
{
    if(operation == nullptr) {
        return;
    }

    const ByteVector frameID("TCMP");
    tag->removeFrames(frameID);
    if(operation->action == PTID3PatchActionRemove) {
        return;
    }

    auto *frame = new TextIdentificationFrame(frameID, String::UTF8);
    frame->setText(String("1", String::Latin1));
    tag->addFrame(frame);
}

void replaceComment(
    Tag *tag,
    const PTID3MetadataOperation *operation
)
{
    if(operation == nullptr) {
        return;
    }

    tag->removeFrames(ByteVector("COMM"));
    if(operation->action == PTID3PatchActionRemove) {
        return;
    }

    auto *frame = new CommentsFrame(String::UTF8);
    frame->setLanguage(ByteVector("eng"));
    frame->setDescription(String());
    frame->setText(String(operation->value, String::UTF8));
    tag->addFrame(frame);
}

void applyOperations(
    Tag *tag,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    if(const auto *operation = findOperation(PTID3MetadataFieldEmbeddedLyrics, operations, operationCount)) {
        tag->removeFrames(ByteVector("USLT"));
        tag->removeFrames(ByteVector("SYLT"));
        if(operation->action == PTID3PatchActionSet) {
            auto *frame = new TagLib::ID3v2::UnsynchronizedLyricsFrame(String::UTF8);
            frame->setLanguage(ByteVector("eng"));
            frame->setText(String(operation->value, String::UTF8));
            tag->addFrame(frame);
        }
    }
    if(const auto *operation = findOperation(PTID3MetadataFieldEmbeddedArtwork, operations, operationCount)) {
        tag->removeFrames(ByteVector("APIC"));
        if(operation->action == PTID3PatchActionSet) {
            auto *frame = new TagLib::ID3v2::AttachedPictureFrame;
            frame->setType(TagLib::ID3v2::AttachedPictureFrame::FrontCover);
            frame->setMimeType(String(operation->value, String::UTF8));
            frame->setPicture(ByteVector(reinterpret_cast<const char *>(operation->data),
                                         static_cast<unsigned int>(operation->dataSize)));
            tag->addFrame(frame);
        }
    }

    constexpr std::array<PTID3MetadataField, 8> textFields = {
        PTID3MetadataFieldTitle,
        PTID3MetadataFieldArtist,
        PTID3MetadataFieldAlbum,
        PTID3MetadataFieldAlbumArtist,
        PTID3MetadataFieldComposer,
        PTID3MetadataFieldGenre,
        PTID3MetadataFieldReleaseDate,
        PTID3MetadataFieldBPM
    };

    for(const auto field : textFields) {
        const auto *operation =
            findOperation(field, operations, operationCount);
        if(operation != nullptr) {
            replaceTextFrame(tag, frameIDForField(field), *operation);
        }
    }

    replaceNumberPair(
        tag,
        ByteVector("TRCK"),
        findOperation(
            PTID3MetadataFieldTrackNumber,
            operations,
            operationCount
        ),
        findOperation(
            PTID3MetadataFieldTrackTotal,
            operations,
            operationCount
        )
    );
    replaceNumberPair(
        tag,
        ByteVector("TPOS"),
        findOperation(
            PTID3MetadataFieldDiscNumber,
            operations,
            operationCount
        ),
        findOperation(
            PTID3MetadataFieldDiscTotal,
            operations,
            operationCount
        )
    );
    replaceCompilation(
        tag,
        findOperation(
            PTID3MetadataFieldCompilation,
            operations,
            operationCount
        )
    );
    replaceComment(
        tag,
        findOperation(
            PTID3MetadataFieldComment,
            operations,
            operationCount
        )
    );
}

TagLib::ID3v2::Version versionForTag(const Tag *tag)
{
    if(tag != nullptr && tag->header() != nullptr &&
       tag->header()->majorVersion() == 3) {
        return TagLib::ID3v2::v3;
    }
    return TagLib::ID3v2::v4;
}

// SFBAudioEngine uses the same field names for Xiph comments and APEv2.
constexpr const char *textKeys[] = {
    "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "COMPOSER", "GENRE",
    "DATE", "TRACKNUMBER", "TRACKTOTAL", "DISCNUMBER", "DISCTOTAL",
    "BPM", "COMPILATION", "DESCRIPTION", "LYRICS"
};
static_assert(std::size(textKeys) == PTID3MetadataFieldEmbeddedArtwork);

std::optional<size_t> numberSeparator(const std::string &raw)
{
    const auto slash = raw.find('/');
    if(slash == std::string::npos || slash == 0 || slash + 1 == raw.size() ||
       raw.find_first_not_of("0123456789") != slash ||
       raw.find_first_not_of("0123456789", slash + 1) != std::string::npos) {
        return std::nullopt;
    }
    return slash;
}

// Keep the original Xiph field lists intact, including duplicate values and
// noncanonical numbers such as 02/10. Only touch explicitly edited fields.
void preserveXiphNumberPair(
    TagLib::Ogg::XiphComment *tag,
    const char *numberKey,
    const char *totalKey,
    const PTID3MetadataOperation *number,
    const PTID3MetadataOperation *total
)
{
    if(number == nullptr && total == nullptr) {
        return;
    }
    const auto &fields = tag->fieldListMap();
    const auto existing = fields.find(numberKey);
    if(existing == fields.end() || existing->second.isEmpty()) {
        return;
    }
    // Xiph uses separate fields, but some taggers encode e.g. 02/10. Only
    // split a numeric pair when one of its components is explicitly edited.
    const auto raw = existing->second.front().to8Bit(true);
    const auto slash = numberSeparator(raw);
    if(!slash) {
        return;
    }
    if(number == nullptr) {
        auto numbers = existing->second;
        numbers.front() = String(raw.substr(0, *slash), String::UTF8);
        tag->removeFields(numberKey);
        for(const auto &value : numbers) {
            tag->addField(numberKey, value, false);
        }
    } else if(total == nullptr && fields.find(totalKey) == fields.end()) {
        tag->addField(totalKey, String(raw.substr(*slash + 1), String::UTF8));
    }
}

template<typename File>
bool writeXiph(const char *path, const PTID3MetadataOperation *operations, size_t count)
{
    File file(path);
    if(!file.isValid() || file.readOnly()) {
        return false;
    }
    constexpr bool nativeFLAC = std::is_same_v<File, TagLib::FLAC::File>;
    constexpr auto maxFLACBlockSize = 0xFFFFFFu;
    TagLib::Ogg::XiphComment *tag;
    if constexpr(nativeFLAC) {
        if(file.hasID3v2Tag()) {
            return false;
        }
        tag = file.xiphComment(true);
    } else {
        tag = file.tag();
    }
    if(tag == nullptr) {
        return false;
    }
    preserveXiphNumberPair(tag, "TRACKNUMBER", "TRACKTOTAL",
        findOperation(PTID3MetadataFieldTrackNumber, operations, count),
        findOperation(PTID3MetadataFieldTrackTotal, operations, count));
    preserveXiphNumberPair(tag, "DISCNUMBER", "DISCTOTAL",
        findOperation(PTID3MetadataFieldDiscNumber, operations, count),
        findOperation(PTID3MetadataFieldDiscTotal, operations, count));
    for(size_t i = 0; i < count; ++i) {
        const auto &op = operations[i];
        if(op.field == PTID3MetadataFieldEmbeddedArtwork) {
            if constexpr(nativeFLAC) { file.removePictures(); }
            tag->removeAllPictures();
            if(op.action == PTID3PatchActionSet) {
                auto *picture = new TagLib::FLAC::Picture;
                picture->setType(TagLib::FLAC::Picture::FrontCover);
                picture->setMimeType(op.value);
                picture->setData(ByteVector(reinterpret_cast<const char *>(op.data),
                                            static_cast<unsigned int>(op.dataSize)));
                if constexpr(nativeFLAC) {
                    file.addPicture(picture);
                    // TagLib drops an oversized block on save and still reports
                    // success. Check the picture header as well as its payload.
                    if(picture->render().size() > maxFLACBlockSize) {
                        throw std::length_error("The FLAC picture exceeds the 24-bit metadata block limit.");
                    }
                } else {
                    tag->addPicture(picture);
                }
            }
        } else {
            const auto key = textKeys[op.field];
            tag->removeFields(key);
            if(op.action == PTID3PatchActionSet) {
                tag->addField(key, String(op.value, String::UTF8));
            }
        }
    }
    if constexpr(nativeFLAC || std::is_same_v<File, TagLib::Ogg::FLAC::File>) {
        // Ogg FLAC stores Base64 pictures in the comment itself. TagLib can
        // silently remove all pictures to make this block fit.
        if(tag->render(false).size() > maxFLACBlockSize) {
            throw std::length_error("The FLAC comment exceeds the 24-bit metadata block limit.");
        }
    }
    return file.save();
}

void preserveAPENumberPair(TagLib::APE::Tag *tag, PTID3MetadataField numberField,
                           PTID3MetadataField totalField,
                           const PTID3MetadataOperation *operations, size_t count)
{
    const auto *number = findOperation(numberField, operations, count);
    const auto *total = findOperation(totalField, operations, count);
    // A combined value such as "02/10" needs splitting only for a one-sided edit.
    if((number == nullptr) == (total == nullptr)) { return; }
    const auto &fields = tag->itemListMap();
    const auto existing = fields.find(textKeys[numberField]);
    if(existing == fields.end()) { return; }
    auto values = existing->second.values();
    if(values.isEmpty()) { return; }
    const auto raw = values.front().to8Bit(true);
    const auto slash = numberSeparator(raw);
    if(!slash) { return; }
    if(!number) {
        values.front() = String(raw.substr(0, *slash), String::UTF8);
        const auto key = existing->second.key();
        tag->setItem(key, TagLib::APE::Item(key, values));
    } else if(fields.find(textKeys[totalField]) == fields.end()) {
        tag->addValue(textKeys[totalField], String(raw.substr(*slash + 1), String::UTF8));
    }
}

// SFB reads ID3v1 before APEv2. Clearing a field must not reveal a stale
// fallback value, but a write to a different field must leave it untouched.
void removeID3v1Fallback(TagLib::ID3v1::Tag *tag, PTID3MetadataField field)
{
    if(!tag) { return; }
    switch(field) {
    case PTID3MetadataFieldTitle: tag->setTitle(String()); break;
    case PTID3MetadataFieldArtist: tag->setArtist(String()); break;
    case PTID3MetadataFieldAlbum: tag->setAlbum(String()); break;
    case PTID3MetadataFieldComment: tag->setComment(String()); break;
    case PTID3MetadataFieldGenre: tag->setGenre(String()); break;
    case PTID3MetadataFieldTrackNumber: tag->setTrack(0); break;
    case PTID3MetadataFieldReleaseDate: tag->setYear(0); break;
    default: break;
    }
}

template<typename File>
bool writeAPE(const char *path, const PTID3MetadataOperation *operations, size_t count)
{
    File file(path);
    if(!file.isValid() || file.readOnly()) { return false; }
    auto *tag = file.APETag(true);
    if(!tag) { return false; }
    preserveAPENumberPair(tag, PTID3MetadataFieldTrackNumber, PTID3MetadataFieldTrackTotal, operations, count);
    preserveAPENumberPair(tag, PTID3MetadataFieldDiscNumber, PTID3MetadataFieldDiscTotal, operations, count);
    for(size_t i = 0; i < count; ++i) {
        const auto &op = operations[i];
        if(op.field == PTID3MetadataFieldEmbeddedArtwork) {
            tag->removeItem("Cover Art (Front)");
            tag->removeItem("Cover Art (Back)");
            if(op.action == PTID3PatchActionSet) {
                // APE artwork begins with a NUL-terminated description.
                ByteVector data(1, '\0');
                data.append(ByteVector(reinterpret_cast<const char *>(op.data),
                                       static_cast<unsigned int>(op.dataSize)));
                tag->setData("Cover Art (Front)", data);
            }
        } else if(op.action == PTID3PatchActionRemove) {
            tag->removeItem(textKeys[op.field]);
            removeID3v1Fallback(file.ID3v1Tag(), op.field);
        } else {
            tag->addValue(textKeys[op.field], String(op.value, String::UTF8));
        }
    }
    return file.save();
}

int mp4Number(const PTID3MetadataOperation &op)
{
    if(op.action == PTID3PatchActionRemove) { return 0; }
    // TagLib stores trkn, disk and tmpo in signed 16-bit components.
    const auto number = std::stoi(op.value);
    if(number <= 0 || number > std::numeric_limits<short>::max()) {
        throw std::out_of_range("Number exceeds the MP4 tag range.");
    }
    return number;
}

bool writeMP4(const char *path, const PTID3MetadataOperation *operations, size_t count)
{
    static constexpr const char *keys[] = {
        "\251nam", "\251ART", "\251alb", "aART", "\251wrt", "\251gen", "\251day",
        "trkn", "trkn", "disk", "disk", "tmpo", "cpil", "\251cmt", "\251lyr", "covr"
    };
    static_assert(std::size(keys) == kFieldCount);
    using namespace TagLib::MP4;
    File file(path);
    if(!file.isValid() || file.readOnly() || !file.tag()) { return false; }
    auto *tag = file.tag();
    for(size_t i = 0; i < count; ++i) {
        const auto &op = operations[i];
        const auto key = keys[op.field];
        if(op.field >= PTID3MetadataFieldTrackNumber && op.field <= PTID3MetadataFieldDiscTotal) {
            auto pair = tag->contains(key) ? tag->item(key).toIntPair() : Item::IntPair{};
            if(op.field == PTID3MetadataFieldTrackNumber || op.field == PTID3MetadataFieldDiscNumber) {
                pair.first = mp4Number(op);
            } else {
                pair.second = mp4Number(op);
            }
            if(pair.first || pair.second) { tag->setItem(key, Item(pair.first, pair.second)); }
            else { tag->removeItem(key); }
        } else if(op.action == PTID3PatchActionRemove) {
            tag->removeItem(key);
        } else if(op.field == PTID3MetadataFieldCompilation) {
            tag->setItem(key, Item(true));
        } else if(op.field == PTID3MetadataFieldBPM) {
            tag->setItem(key, Item(mp4Number(op)));
        } else if(op.field == PTID3MetadataFieldEmbeddedArtwork) {
            const auto type = std::strcmp(op.value, "image/png") == 0 ? CoverArt::PNG : CoverArt::JPEG;
            CoverArtList pictures;
            pictures.append(CoverArt(type, ByteVector(reinterpret_cast<const char *>(op.data),
                                                      static_cast<unsigned int>(op.dataSize))));
            tag->setItem(key, Item(pictures));
        } else {
            tag->setItem(key, Item(TagLib::StringList(String(op.value, String::UTF8))));
        }
    }
    return file.save();
}

bool writeMPEG(
    const char *path,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    TagLib::MPEG::File file(path, true, TagLib::AudioProperties::Fast);
    auto *tag = file.ID3v2Tag(true);
    const auto version = versionForTag(tag);
    applyOperations(tag, operations, operationCount);
    return file.save(
        TagLib::MPEG::File::ID3v2,
        TagLib::File::StripNone,
        version,
        TagLib::File::DoNotDuplicate
    );
}

bool writeWAVE(
    const char *path,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    TagLib::RIFF::WAV::File file(
        path,
        true,
        TagLib::AudioProperties::Fast
    );
    auto *tag = file.ID3v2Tag();
    const auto version = versionForTag(tag);
    applyOperations(tag, operations, operationCount);
    return file.save(
        TagLib::RIFF::WAV::File::ID3v2,
        TagLib::File::StripNone,
        version
    );
}

bool writeAIFF(
    const char *path,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    TagLib::RIFF::AIFF::File file(
        path,
        true,
        TagLib::AudioProperties::Fast
    );
    auto *tag = file.tag();
    const auto version = versionForTag(tag);
    applyOperations(tag, operations, operationCount);
    return file.save(version);
}

bool writeTrueAudio(
    const char *path,
    const PTID3MetadataOperation *operations,
    size_t operationCount
)
{
    TagLib::TrueAudio::File file(
        path,
        true,
        TagLib::AudioProperties::Fast
    );
    auto *tag = file.ID3v2Tag(true);
    applyOperations(tag, operations, operationCount);
    return file.save();
}

} // namespace

PTID3ContainerKind PTID3ProbeContainerAtPath(const char *path)
{
    return probeContainer(path);
}

PTAPETotals PTAPECombinedTotalsAtPath(const char *path)
{
    if(!path) { return {}; }
    try {
        TagLib::FileStream stream(path, true);
        if(!stream.isOpen()) { return {}; }
        TagLib::FileRef file(&stream, false);
        if(file.isNull()) { return {}; }
        const auto fields = file.properties();
        auto total = [&](const char *key) {
            const auto values = fields.value(key);
            if(values.size() != 1) { return 0; }
            const auto raw = values.front().to8Bit(true);
            const auto slash = numberSeparator(raw);
            if(!slash) { return 0; }
            int result = 0;
            std::from_chars(raw.data() + *slash + 1, raw.data() + raw.size(), result);
            return result;
        };
        return {total("TRACKNUMBER"), total("DISCNUMBER")};
    } catch(...) {
        return {};
    }
}

bool PTMP4CopyTextAtPath(const char *path, char **lyrics, char **grouping)
{
    if(!path || !lyrics || !grouping) { return false; }
    *lyrics = nullptr;
    *grouping = nullptr;
    try {
        TagLib::FileStream stream(path, true);
        if(!stream.isOpen()) { return false; }
        TagLib::MP4::File file(&stream, false);
        if(!file.isValid() || !file.tag()) { return false; }
        auto copy = [&](const char *key, char **output) {
            if(!file.tag()->contains(key)) { return true; }
            *output = strdup(file.tag()->item(key).toStringList().toString().toCString(true));
            return *output != nullptr;
        };
        return copy("\251lyr", lyrics) && copy("\251grp", grouping);
    } catch(...) {
        return false;
    }
}

bool PTID3WriteMetadataAtPath(
    const char *path,
    const PTID3MetadataOperation *operations,
    size_t operationCount,
    char *errorBuffer,
    size_t errorBufferCapacity
)
{
    if(errorBuffer != nullptr && errorBufferCapacity > 0) {
        errorBuffer[0] = '\0';
    }

    std::string validationError;
    if(path == nullptr || path[0] == '\0') {
        setError(errorBuffer, errorBufferCapacity, "The file path is missing.");
        return false;
    }
    if(!validateOperations(operations, operationCount, validationError)) {
        setError(errorBuffer, errorBufferCapacity, validationError);
        return false;
    }

    try {
        bool saved = false;
        switch(probeContainer(path)) {
        case PTID3ContainerKindMPEG:
            saved = writeMPEG(path, operations, operationCount);
            break;
        case PTID3ContainerKindWAVE:
            saved = writeWAVE(path, operations, operationCount);
            break;
        case PTID3ContainerKindAIFF:
            saved = writeAIFF(path, operations, operationCount);
            break;
        case PTID3ContainerKindTrueAudio:
            saved = writeTrueAudio(path, operations, operationCount);
            break;
        case PTID3ContainerKindUnsafeID3Carrier:
            setError(
                errorBuffer,
                errorBufferCapacity,
                "This ID3 container does not have a verified selective writer."
            );
            return false;
        case PTID3ContainerKindFLAC:
            saved = writeXiph<TagLib::FLAC::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindVorbis:
            saved = writeXiph<TagLib::Ogg::Vorbis::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindOggFLAC:
            saved = writeXiph<TagLib::Ogg::FLAC::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindOpus:
            saved = writeXiph<TagLib::Ogg::Opus::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindSpeex:
            saved = writeXiph<TagLib::Ogg::Speex::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindMP4:
            saved = writeMP4(path, operations, operationCount);
            break;
        case PTID3ContainerKindAPE:
            saved = writeAPE<TagLib::APE::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindMPC:
            saved = writeAPE<TagLib::MPC::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindWavPack:
            saved = writeAPE<TagLib::WavPack::File>(path, operations, operationCount);
            break;
        case PTID3ContainerKindNone:
            setError(
                errorBuffer,
                errorBufferCapacity,
                "The file is not a supported metadata container."
            );
            return false;
        }

        if(!saved) {
            setError(
                errorBuffer,
                errorBufferCapacity,
                "TagLib could not save the audio tags."
            );
        }
        return saved;
    } catch(const std::exception &exception) {
        setError(errorBuffer, errorBufferCapacity, exception.what());
        return false;
    } catch(...) {
        setError(
            errorBuffer,
            errorBufferCapacity,
            "An unknown ID3 write error occurred."
        );
        return false;
    }
}
