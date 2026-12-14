#!/usr/bin/env python3
"""Copies an OpenAPI document, rewriting what the Swift generator rejects or drops.

- Jellyfin's published spec puts `allowEmptyValue` on response header objects
  (e.g. Retry-After on 503s). OpenAPI only allows it on query parameters, and
  OpenAPIKit refuses the whole document.
- allstarr (ASP.NET) writes a nullable object as `oneOf: [{type: null}, {$ref}]`.
  The generator skips the null branch and silently drops the whole property, so
  such properties become a plain optional `$ref` instead.
- allstarr also writes nullable string enums without a type, or typed
  `["null", "string"]` (`enum: ["personal", "shared", null]`), which become an untyped
  value; they get `type: string` and lose the null (the property is already optional).
- Since its schema cleanup allstarr writes nullable objects as
  `type: ["null", "object"]` plus `anyOf: [{$ref}, {type: null}]`; same treatment.
- allstarr added lyrics-version fields as required, but servers without the
  `lyricsVersions` capability don't send them; they are optional here so Songbird keeps
  working with older allstarr servers (see OPTIONAL_FOR_OLDER_SERVERS).
- Both specs mark objects `additionalProperties: false`, so the generated decoders throw
  on any key they don't know. Newer servers add keys (Jellyfin 12 added fields to
  MediaStream and every song failed to decode), so unknown keys are ignored instead.

- allstarr adds fields of its own to Jellyfin's items: a synced playlist's kind
  (AllstarrPlaylistKind: "Yours", "Feed", "Followed", or "Mix" for its mixes), a mix's kind, section,
  state and source, whether a playlist is read-only (AllstarrReadOnly), why a song is in a mix, and where a similar album comes from with its service's
  mark (AllstarrSource, AllstarrProvider). They're added to BaseItemDto as optional fields (see
  ALLSTARR_ITEM_FIELDS); plain Jellyfin never sends them, so they decode as nil there.

The upstream files in APIs/ stay as published; generation reads the cleaned copy.

Usage: sanitize-openapi.py <in.json> <out.json>
"""
import json
import sys

# Properties newer servers send but older ones don't: never required, so both decode.
OPTIONAL_FOR_OLDER_SERVERS = {
    "ClientLyricsSource": {"providerId", "providerName", "title", "artist", "album", "durationMs"},
    "ClientCapabilities": {"library"},
    "ClientMixItem": {"artworkUrl"},
}


# allstarr's own fields on Jellyfin items, all optional strings.
ALLSTARR_ITEM_FIELDS = {
    "AllstarrPlaylistKind": "A synced playlist's kind: Yours, Feed, Followed, Mix for an allstarr mix, or Smart for a smart playlist.",
    "AllstarrMixKind": "An allstarr mix's kind, such as daily-1, discover-weekly or external.",
    "AllstarrMixSection": "Where an allstarr mix belongs: madeForYou, moods, custom or yourServices.",
    "AllstarrMixState": "Whether an allstarr mix is ready, building, waiting for listening, or empty.",
    "AllstarrMixSource": "The service an external mix comes from, such as lastfm or listenbrainz.",
    "AllstarrReason": "Why allstarr put a song in a mix.",
    "AllstarrSource": "Where a similar album comes from: library, or the service's id.",
}

# The service mark on allstarr's similar albums: its id, name and icon paths on the server.
ALLSTARR_PROVIDER = {
    "type": "object",
    "description": "The service a similar album comes from, with its icon and one-color glyph paths.",
    "properties": {key: {"type": "string"} for key in ("id", "name", "iconUrl", "glyphUrl")},
}


def is_null_schema(schema):
    return isinstance(schema, dict) and schema.get("type") == "null" and len(schema) == 1


def is_nullable_enum(schema):
    return isinstance(schema, dict) and isinstance(schema.get("enum"), list) and None in schema["enum"]


def unwrap_nullable(schema):
    """Returns X for `oneOf`/`anyOf: [{type: null}, X]`, else None."""
    if not isinstance(schema, dict):
        return None
    for key in ("oneOf", "anyOf"):
        options = schema.get(key)
        # A sibling `type` listing null (["null", "object"]) adds nothing to the union.
        extra = set(schema) - {key}
        nullable_type = isinstance(schema.get("type"), list) and "null" in schema["type"]
        if isinstance(options, list) and len(options) == 2 and (not extra or (extra == {"type"} and nullable_type)):
            rest = [option for option in options if not is_null_schema(option)]
            if len(rest) == 1:
                return rest[0]
    return None


def clean(node):
    if isinstance(node, dict):
        values = node.get("enum")
        kind = node.get("type")
        if isinstance(kind, list) and "null" in kind and len(kind) == 2 and "string" in kind:
            kind = None
        if isinstance(values, list) and kind is None:
            strings = [value for value in values if value is not None]
            if strings and all(isinstance(value, str) for value in strings):
                node["type"] = "string"
                node["enum"] = strings
        properties = node.get("properties")
        if isinstance(properties, dict):
            for name, schema in list(properties.items()):
                inner = unwrap_nullable(schema)
                if inner is not None:
                    properties[name] = inner
                if inner is not None or is_nullable_enum(schema):
                    # Losing the null must not make the property required: null decodes as nil.
                    if name in node.get("required", []):
                        node["required"].remove(name)
        if node.get("additionalProperties") is False:
            del node["additionalProperties"]
        headers = node.get("headers")
        if isinstance(headers, dict):
            for header in headers.values():
                if isinstance(header, dict):
                    header.pop("allowEmptyValue", None)
        for value in node.values():
            clean(value)
    elif isinstance(node, list):
        for value in node:
            clean(value)


source, target = sys.argv[1], sys.argv[2]
with open(source) as f:
    spec = json.load(f)
clean(spec)
for name, optional in OPTIONAL_FOR_OLDER_SERVERS.items():
    schema = spec.get("components", {}).get("schemas", {}).get(name)
    if isinstance(schema, dict) and isinstance(schema.get("required"), list):
        schema["required"] = [key for key in schema["required"] if key not in optional]
item = spec.get("components", {}).get("schemas", {}).get("BaseItemDto")
if isinstance(item, dict) and isinstance(item.get("properties"), dict):
    for name, description in ALLSTARR_ITEM_FIELDS.items():
        item["properties"].setdefault(name, {"type": "string", "description": description})
    # On playlists allstarr builds itself (mixes, smart playlists): adding, removing and reordering are refused.
    item["properties"].setdefault("AllstarrReadOnly", {
        "type": "boolean",
        "description": "True on a playlist allstarr builds itself, whose songs the listener can't change.",
    })
    # When a song joined a synced playlist, on that playlist's rows; left out when allstarr doesn't know.
    item["properties"].setdefault("AllstarrPlaylistAddedAt", {
        "type": "string", "format": "date-time", "nullable": True,
        "description": "When this song joined the synced playlist it is listed in; absent when unknown.",
    })
    # When the listener favorited the item through allstarr, on the rows of a favorites list; left out for a
    # favorite older than that record or set straight in Jellyfin.
    item["properties"].setdefault("AllstarrFavoritedAt", {
        "type": "string", "format": "date-time", "nullable": True,
        "description": "When the listener favorited this item through allstarr; absent for a favorite older than that record.",
    })
    spec["components"]["schemas"].setdefault("AllstarrItemProvider", ALLSTARR_PROVIDER)
    item["properties"].setdefault("AllstarrProvider", {"$ref": "#/components/schemas/AllstarrItemProvider"})
with open(target, "w") as f:
    json.dump(spec, f)
