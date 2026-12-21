// The generated enums hold the values of the Jellyfin version the client was generated from. A newer server adds some
// (Jellyfin 12 has a person type of its own), and one of them on one song failed the whole page. In what pages read, a
// value this version doesn't know counts as absent instead.
//
// The generated types' synthesized decoding picks these `decodeIfPresent` overloads for the types listed below.
// Settings that are read, changed and written back (`DisplayPreferencesDto`) are left out: losing a value there would
// save the loss.

/// A value from a fixed list on the server, optional wherever it appears.
protocol ListedValue: Decodable {}

extension KeyedDecodingContainer {
    func decodeIfPresent<Value: ListedValue>(_ type: Value.Type, forKey key: Key) throws -> Value? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try? decode(type, forKey: key)
    }

    func decodeIfPresent<Value: ListedValue>(_ type: [Value].Type, forKey key: Key) throws -> [Value]? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try decode([KnownValue<Value>].self, forKey: key).compactMap(\.value)
    }
}

private struct KnownValue<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension Components.Schemas.BaseItemDto.ExtraTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.Video3DFormatPayload: ListedValue {}
extension Components.Schemas.BaseItemDto.PlayAccessPayload: ListedValue {}
extension Components.Schemas.BaseItemDto._TypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.CollectionTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.VideoTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.LocationTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.IsoTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.MediaTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.ImageOrientationPayload: ListedValue {}
extension Components.Schemas.BaseItemDto.ChannelTypePayload: ListedValue {}
extension Components.Schemas.BaseItemDto.AudioPayload: ListedValue {}
extension Components.Schemas.DayOfWeek: ListedValue {}
extension Components.Schemas.MetadataField: ListedValue {}
extension Components.Schemas.BaseItemPerson._TypePayload: ListedValue {}

extension Components.Schemas.MediaSourceInfo._ProtocolPayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.EncoderProtocolPayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo._TypePayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.VideoTypePayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.IsoTypePayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.Video3DFormatPayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.TimestampPayload: ListedValue {}
extension Components.Schemas.MediaSourceInfo.TranscodingSubProtocolPayload: ListedValue {}
extension Components.Schemas.MediaStream.VideoRangePayload: ListedValue {}
extension Components.Schemas.MediaStream.VideoRangeTypePayload: ListedValue {}
extension Components.Schemas.MediaStream.AudioSpatialFormatPayload: ListedValue {}
extension Components.Schemas.MediaStream._TypePayload: ListedValue {}
extension Components.Schemas.MediaStream.DeliveryMethodPayload: ListedValue {}

extension Components.Schemas.SearchHint._TypePayload: ListedValue {}
extension Components.Schemas.SearchHint.MediaTypePayload: ListedValue {}

extension Components.Schemas.UserConfiguration.SubtitleModePayload: ListedValue {}
extension Components.Schemas.UserPolicy.SyncPlayAccessPayload: ListedValue {}
extension Components.Schemas.UnratedItem: ListedValue {}
extension Components.Schemas.AccessSchedule.DayOfWeekPayload: ListedValue {}
