//! The types and messages of the Language Server Protocol, version 3.18.0.
//!
//! Written by `bay lsp-types` from the protocol's own model of itself
//! (`testdata/lsp`), and not by hand. A type and a message have the
//! protocol's names, `LSPAny` as `LspAny`; a member, a choice and a word have
//! theirs in snake_case.
//! A choice without a name has that of the type and the member it is in. A
//! message of a set that a later version of the protocol adds a word or a
//! number to still reads, and is written as it came.
//!
//! The descriptions are the protocol's, from its model:
//!
//! Copyright (c) Microsoft Corporation. MIT License.
//!
//! Permission is hereby granted, free of charge, to any person obtaining a
//! copy of this software and associated documentation files (the "Software"),
//! to deal in the Software without restriction, including without limitation
//! the rights to use, copy, modify, merge, publish, distribute, sublicense,
//! and/or sell copies of the Software, and to permit persons to whom the
//! Software is furnished to do so, subject to the following conditions: The
//! above copyright notice and this permission notice shall be included in all
//! copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED
//! "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
//! NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
//! PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
//! HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN
//! ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
//! CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
const strand = @import("strand");
const fields = @import("fields.zig");
const described = @import("../described.zig");

const Pairs = strand.core.Pairs;
const Code = strand.jsonrpc.Code;

/// The version of the protocol these are of.
pub const version = "3.18.0";

/// Any JSON value, as it came.
pub const Raw = strand.json.Raw;

/// A URI as text.
pub const Uri = []const u8;
/// The URI of a document, as text.
pub const DocumentUri = []const u8;

/// Which side sends a message.
pub const Direction = enum { client_to_server, server_to_client, both };

// The types.
pub const ImplementationParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a location inside a resource, such as a line
/// inside a text file.
pub const Location = struct {
    uri: DocumentUri,
    range: Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ImplementationRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeDefinitionParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeDefinitionRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A workspace folder inside a client.
pub const WorkspaceFolder = struct {
    /// The associated URI for this workspace folder.
    uri: Uri,
    /// The name of the workspace folder. Used to refer to this
    /// workspace folder in the user interface.
    name: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a `workspace/didChangeWorkspaceFolders` notification.
pub const DidChangeWorkspaceFoldersParams = struct {
    /// The actual workspace folder change event.
    event: WorkspaceFoldersChangeEvent,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a configuration request.
pub const ConfigurationParams = struct {
    items: []const ConfigurationItem,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a DocumentColorRequest.
pub const DocumentColorParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a color range from a document.
pub const ColorInformation = struct {
    /// The range in the document where this color appears.
    range: Range,
    /// The actual color value for this color range.
    color: Color,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DocumentColorRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a ColorPresentationRequest.
pub const ColorPresentationParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The color to request presentations for.
    color: Color,
    /// The range where the color would be inserted. Serves as a context.
    range: Range,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ColorPresentation = struct {
    /// The label of this color presentation. It will be shown on the color
    /// picker header. By default this is also the text that is inserted when selecting
    /// this color presentation.
    label: []const u8,
    /// An edit which is applied to a document when selecting
    /// this presentation for the color.  When `falsy` the label
    /// is used.
    text_edit: ?TextEdit = null,
    /// An optional array of additional text edits that are applied when
    /// selecting this color presentation. Edits must not overlap with the main edit nor with themselves.
    additional_text_edits: ?[]const TextEdit = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a FoldingRangeRequest.
pub const FoldingRangeParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a folding range. To be valid, start and end line must be bigger than zero and smaller
/// than the number of lines in the document. Clients are free to ignore invalid ranges.
pub const FoldingRange = struct {
    /// The zero-based start line of the range to fold. The folded area starts after the line's last character.
    /// To be valid, the end must be zero or larger and smaller than the number of lines in the document.
    start_line: u32,
    /// The zero-based character offset from where the folded range starts. If not defined, defaults to the length of the start line.
    start_character: ?u32 = null,
    /// The zero-based end line of the range to fold. The folded area ends with the line's last character.
    /// To be valid, the end must be zero or larger and smaller than the number of lines in the document.
    end_line: u32,
    /// The zero-based character offset before the folded range ends. If not defined, defaults to the length of the end line.
    end_character: ?u32 = null,
    /// Describes the kind of the folding range such as 'comment' or 'region'. The kind
    /// is used to categorize folding ranges and used by commands like 'Fold all comments'.
    /// See FoldingRangeKind for an enumeration of standardized kinds.
    kind: ?FoldingRangeKind = null,
    /// The text that the client should show when the specified range is
    /// collapsed. If not defined or not supported by the client, a default
    /// will be chosen by the client.
    collapsed_text: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const FoldingRangeRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DeclarationParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DeclarationRegistrationOptions = struct {
    work_done_progress: ?bool = null,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A parameter literal used in selection range requests.
pub const SelectionRangeParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The positions inside the text document.
    positions: []const Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A selection range represents a part of a selection hierarchy. A selection range
/// may have a parent selection range that contains it.
pub const SelectionRange = struct {
    /// The range of this selection range.
    range: Range,
    /// The parent selection range containing this range. Therefore `parent.range` must contain `this.range`.
    parent: ?*const SelectionRange = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SelectionRangeRegistrationOptions = struct {
    work_done_progress: ?bool = null,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressCreateParams = struct {
    /// The token to be used to report progress.
    token: ProgressToken,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressCancelParams = struct {
    /// The token to be used to report progress.
    token: ProgressToken,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `textDocument/prepareCallHierarchy` request.
pub const CallHierarchyPrepareParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents programming constructs like functions or constructors in the context
/// of call hierarchy.
pub const CallHierarchyItem = struct {
    /// The name of this item.
    name: []const u8,
    /// The kind of this item.
    kind: SymbolKind,
    /// Tags for this item.
    tags: ?[]const SymbolTag = null,
    /// More detail for this item, e.g. the signature of a function.
    detail: ?[]const u8 = null,
    /// The resource identifier of this item.
    uri: DocumentUri,
    /// The range enclosing this symbol not including leading/trailing whitespace but everything else, e.g. comments and code.
    range: Range,
    /// The range that should be selected and revealed when this symbol is being picked, e.g. the name of a function.
    /// Must be contained by the `range`.
    selection_range: Range,
    /// A data entry field that is preserved between a call hierarchy prepare and
    /// incoming calls or outgoing calls requests.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Call hierarchy options used during static or dynamic registration.
pub const CallHierarchyRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `callHierarchy/incomingCalls` request.
pub const CallHierarchyIncomingCallsParams = struct {
    item: CallHierarchyItem,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents an incoming call, e.g. a caller of a method or constructor.
pub const CallHierarchyIncomingCall = struct {
    /// The item that makes the call.
    from: CallHierarchyItem,
    /// The ranges at which the calls appear. This is relative to the caller
    /// denoted by `this.from`.
    from_ranges: []const Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `callHierarchy/outgoingCalls` request.
pub const CallHierarchyOutgoingCallsParams = struct {
    item: CallHierarchyItem,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents an outgoing call, e.g. calling a getter from a method or a method from a constructor etc.
pub const CallHierarchyOutgoingCall = struct {
    /// The item that is called.
    to: CallHierarchyItem,
    /// The range at which this item is called. This is the range relative to the caller, e.g the item
    /// passed to `provideCallHierarchyOutgoingCalls`
    /// and not `this.to`.
    from_ranges: []const Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokens = struct {
    /// An optional result id. If provided and clients support delta updating
    /// the client will include the result id in the next semantic token request.
    /// A server can then instead of computing all semantic tokens again simply
    /// send a delta.
    result_id: ?[]const u8 = null,
    /// The actual tokens.
    data: []const u32,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensPartialResult = struct {
    data: []const u32,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The legend used by the server
    legend: SemanticTokensLegend,
    /// Server supports providing semantic tokens for a specific range
    /// of a document.
    range: ?SemanticTokensOptionsRange = null,
    /// Server supports providing semantic tokens for a full document.
    full: ?SemanticTokensOptionsFull = null,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensDeltaParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The result id of a previous response. The result Id can either point to a full response
    /// or a delta response depending on what was received last.
    previous_result_id: []const u8,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensDelta = struct {
    result_id: ?[]const u8 = null,
    /// The semantic token edits to transform a previous result into a new result.
    edits: []const SemanticTokensEdit,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensDeltaPartialResult = struct {
    edits: []const SemanticTokensEdit,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensRangeParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The range the semantic tokens are requested for.
    range: Range,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Params to show a resource in the UI.
pub const ShowDocumentParams = struct {
    /// The uri to show.
    uri: Uri,
    /// Indicates to show the resource in an external program.
    /// To show, for example, `https://code.visualstudio.com/`
    /// in the default WEB browser set `external` to `true`.
    external: ?bool = null,
    /// An optional property to indicate whether the editor
    /// showing the document should take focus or not.
    /// Clients might ignore this property if an external
    /// program is started.
    take_focus: ?bool = null,
    /// An optional selection range if the document is a text
    /// document. Clients might ignore the property if an
    /// external program is started or the file is not a text
    /// file.
    selection: ?Range = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The result of a showDocument request.
pub const ShowDocumentResult = struct {
    /// A boolean indicating if the show was successful.
    success: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const LinkedEditingRangeParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The result of a linked editing range request.
pub const LinkedEditingRanges = struct {
    /// A list of ranges that can be edited together. The ranges must have
    /// identical length and contain identical text content. The ranges cannot overlap.
    ranges: []const Range,
    /// An optional word pattern (regular expression) that describes valid contents for
    /// the given ranges. If no pattern is provided, the client configuration's word
    /// pattern will be used.
    word_pattern: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const LinkedEditingRangeRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in notifications/requests for user-initiated creation of
/// files.
pub const CreateFilesParams = struct {
    /// An array of all files/folders created in this operation.
    files: []const FileCreate,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A workspace edit represents changes to many resources managed in the workspace. The edit
/// should either provide `changes` or `documentChanges`. If documentChanges are present
/// they are preferred over `changes` if the client can handle versioned document edits.
///
/// Since version 3.13.0 a workspace edit can contain resource operations as well. If resource
/// operations are present clients need to execute the operations in the order in which they
/// are provided. So a workspace edit for example can consist of the following two changes:
/// (1) a create file a.txt and (2) a text document edit which insert text into file a.txt.
///
/// An invalid sequence (e.g. (1) delete file a.txt and (2) insert text into file a.txt) will
/// cause failure of the operation. How the client recovers from the failure is described by
/// the client capability: `workspace.workspaceEdit.failureHandling`
pub const WorkspaceEdit = struct {
    /// Holds changes to existing resources.
    changes: ?Pairs(DocumentUri, []const TextEdit) = null,
    /// Depending on the client capability `workspace.workspaceEdit.resourceOperations` document changes
    /// are either an array of `TextDocumentEdit`s to express changes to n different text documents
    /// where each text document edit addresses a specific version of a text document. Or it can contain
    /// above `TextDocumentEdit`s mixed with create, rename and delete file / folder operations.
    ///
    /// Whether a client supports versioned document edits is expressed via
    /// `workspace.workspaceEdit.documentChanges` client capability.
    ///
    /// If a client neither supports `documentChanges` nor `workspace.workspaceEdit.resourceOperations` then
    /// only plain `TextEdit`s using the `changes` property are supported.
    document_changes: ?[]const WorkspaceEditDocumentChanges = null,
    /// A map of change annotations that can be referenced in `AnnotatedTextEdit`s or create, rename and
    /// delete file / folder operations.
    ///
    /// Whether clients honor this property depends on the client capability `workspace.changeAnnotationSupport`.
    change_annotations: ?Pairs(ChangeAnnotationIdentifier, ChangeAnnotation) = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceEditDocumentChanges = union(enum) {
    text_document_edit: TextDocumentEdit,
    create_file: CreateFile,
    rename_file: RenameFile,
    delete_file: DeleteFile,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The options to register for file operations.
pub const FileOperationRegistrationOptions = struct {
    /// The actual filters.
    filters: []const FileOperationFilter,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in notifications/requests for user-initiated renames of
/// files.
pub const RenameFilesParams = struct {
    /// An array of all files/folders renamed in this operation. When a folder is renamed, only
    /// the folder will be included, and not its children.
    files: []const FileRename,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in notifications/requests for user-initiated deletes of
/// files.
pub const DeleteFilesParams = struct {
    /// An array of all files/folders deleted in this operation.
    files: []const FileDelete,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const MonikerParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Moniker definition to match LSIF 0.5 moniker definition.
pub const Moniker = struct {
    /// The scheme of the moniker. For example tsc or .Net
    scheme: []const u8,
    /// The identifier of the moniker. The value is opaque in LSIF however
    /// schema owners are allowed to define the structure if they want.
    identifier: []const u8,
    /// The scope in which the moniker is unique
    unique: UniquenessLevel,
    /// The moniker kind if known.
    kind: ?MonikerKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const MonikerRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `textDocument/prepareTypeHierarchy` request.
pub const TypeHierarchyPrepareParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeHierarchyItem = struct {
    /// The name of this item.
    name: []const u8,
    /// The kind of this item.
    kind: SymbolKind,
    /// Tags for this item.
    tags: ?[]const SymbolTag = null,
    /// More detail for this item, e.g. the signature of a function.
    detail: ?[]const u8 = null,
    /// The resource identifier of this item.
    uri: DocumentUri,
    /// The range enclosing this symbol not including leading/trailing whitespace
    /// but everything else, e.g. comments and code.
    range: Range,
    /// The range that should be selected and revealed when this symbol is being
    /// picked, e.g. the name of a function. Must be contained by the
    /// `range`.
    selection_range: Range,
    /// A data entry field that is preserved between a type hierarchy prepare and
    /// supertypes or subtypes requests. It could also be used to identify the
    /// type hierarchy in the server, helping improve the performance on
    /// resolving supertypes and subtypes.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Type hierarchy options used during static or dynamic registration.
pub const TypeHierarchyRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `typeHierarchy/supertypes` request.
pub const TypeHierarchySupertypesParams = struct {
    item: TypeHierarchyItem,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameter of a `typeHierarchy/subtypes` request.
pub const TypeHierarchySubtypesParams = struct {
    item: TypeHierarchyItem,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A parameter literal used in inline value requests.
pub const InlineValueParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The document range for which inline values information will be returned.
    range: Range,
    /// Additional information about the context in which inline values information was
    /// requested.
    context: InlineValueContext,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inline value options used during static or dynamic registration.
pub const InlineValueRegistrationOptions = struct {
    work_done_progress: ?bool = null,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A parameter literal used in inlay hint requests.
pub const InlayHintParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The document range for which inlay hints should be computed.
    range: Range,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inlay hint information.
pub const InlayHint = struct {
    /// The position of this hint.
    ///
    /// If multiple hints have the same position, they will be shown in the order
    /// they appear in the response.
    position: Position,
    /// The label of this hint. A human readable string or an array of
    /// InlayHintLabelPart label parts.
    ///
    /// *Note* that neither the string nor the label part can be empty.
    label: InlayHintLabel,
    /// The kind of this hint. Can be omitted in which case the client
    /// should fall back to a reasonable default.
    kind: ?InlayHintKind = null,
    /// Optional text edits that are performed when accepting this inlay hint.
    ///
    /// *Note* that edits are expected to change the document so that the inlay
    /// hint (or its nearest variant) is now part of the document and the inlay
    /// hint itself is now obsolete.
    text_edits: ?[]const TextEdit = null,
    /// The tooltip text when you hover over this item.
    tooltip: ?InlayHintTooltip = null,
    /// Render padding before the hint.
    ///
    /// Note: Padding should use the editor's background color, not the
    /// background color of the hint itself. That means padding can be used
    /// to visually align/separate an inlay hint.
    padding_left: ?bool = null,
    /// Render padding after the hint.
    ///
    /// Note: Padding should use the editor's background color, not the
    /// background color of the hint itself. That means padding can be used
    /// to visually align/separate an inlay hint.
    padding_right: ?bool = null,
    /// A data entry field that is preserved on an inlay hint between
    /// a `textDocument/inlayHint` and a `inlayHint/resolve` request.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InlayHintTooltip = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InlayHintLabel = union(enum) {
    string: []const u8,
    inlay_hint_label_part_array: []const InlayHintLabelPart,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inlay hint options used during static or dynamic registration.
pub const InlayHintRegistrationOptions = struct {
    /// The server provides support to resolve additional
    /// information for an inlay hint item.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters of the document diagnostic request.
pub const DocumentDiagnosticParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The additional identifier  provided during registration.
    identifier: ?[]const u8 = null,
    /// The result id of a previous response if provided.
    previous_result_id: ?[]const u8 = null,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Cancellation data returned from a diagnostic request.
pub const DiagnosticServerCancellationData = struct {
    retrigger_request: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Diagnostic registration options.
pub const DiagnosticRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// An optional identifier under which the diagnostics are
    /// managed by the client.
    identifier: ?[]const u8 = null,
    /// Whether the language has inter file dependencies meaning that
    /// editing code in one file can result in a different diagnostic
    /// set in another file. Inter file dependencies are common for
    /// most programming languages and typically uncommon for linters.
    inter_file_dependencies: bool,
    /// The server provides support for workspace diagnostics as well.
    workspace_diagnostics: bool,
    work_done_progress: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters of the workspace diagnostic request.
pub const WorkspaceDiagnosticParams = struct {
    /// The additional identifier provided during registration.
    identifier: ?[]const u8 = null,
    /// The currently known diagnostic reports with their
    /// previous result ids.
    previous_result_ids: []const PreviousResultId,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A workspace diagnostic report.
pub const WorkspaceDiagnosticReport = struct {
    items: []const WorkspaceDocumentDiagnosticReport,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A partial result for a workspace diagnostic report.
pub const WorkspaceDiagnosticReportPartialResult = struct {
    items: []const WorkspaceDocumentDiagnosticReport,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The params sent in an open notebook document notification.
pub const DidOpenNotebookDocumentParams = struct {
    /// The notebook document that got opened.
    notebook_document: NotebookDocument,
    /// The text documents that represent the content
    /// of a notebook cell.
    cell_text_documents: []const TextDocumentItem,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options specific to a notebook.
pub const NotebookDocumentSyncRegistrationOptions = struct {
    /// The notebooks to be synced
    notebook_selector: []const NotebookDocumentSyncOptionsNotebookSelector,
    /// Whether save notification should be forwarded to
    /// the server. Will only be honored if mode === `notebook`.
    save: ?bool = null,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The params sent in a change notebook document notification.
pub const DidChangeNotebookDocumentParams = struct {
    /// The notebook document that did change. The version number points
    /// to the version after all provided changes have been applied. If
    /// only the text document content of a cell changes the notebook version
    /// doesn't necessarily have to change.
    notebook_document: VersionedNotebookDocumentIdentifier,
    /// The actual changes to the notebook document.
    ///
    /// The changes describe single state changes to the notebook document.
    /// So if there are two changes c1 (at array index 0) and c2 (at array
    /// index 1) for a notebook in state S then c1 moves the notebook from
    /// S to S' and c2 from S' to S''. So c1 is computed on the state S and
    /// c2 is computed on the state S'.
    ///
    /// To mirror the content of a notebook using change events use the following approach:
    /// - start with the same initial content
    /// - apply the 'notebookDocument/didChange' notifications in the order you receive them.
    /// - apply the `NotebookChangeEvent`s in a single notification in the order
    ///   you receive them.
    change: NotebookDocumentChangeEvent,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The params sent in a save notebook document notification.
pub const DidSaveNotebookDocumentParams = struct {
    /// The notebook document that got saved.
    notebook_document: NotebookDocumentIdentifier,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The params sent in a close notebook document notification.
pub const DidCloseNotebookDocumentParams = struct {
    /// The notebook document that got closed.
    notebook_document: NotebookDocumentIdentifier,
    /// The text documents that represent the content
    /// of a notebook cell that got closed.
    cell_text_documents: []const TextDocumentIdentifier,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A parameter literal used in inline completion requests.
pub const InlineCompletionParams = struct {
    /// Additional information about the context in which inline completions were
    /// requested.
    context: InlineCompletionContext,
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a collection of inline completion items to be presented in the editor.
pub const InlineCompletionList = struct {
    /// The inline completion items
    items: []const InlineCompletionItem,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An inline completion item represents a text snippet that is proposed inline to complete text that is being typed.
pub const InlineCompletionItem = struct {
    /// The text to replace the range with. Must be set.
    insert_text: InlineCompletionItemInsertText,
    /// A text that is used to decide if this inline completion should be shown. When `falsy` the InlineCompletionItem.insertText is used.
    filter_text: ?[]const u8 = null,
    /// The range to replace. Must begin and end on the same line.
    range: ?Range = null,
    /// An optional Command that is executed *after* inserting this completion.
    command: ?Command = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InlineCompletionItemInsertText = union(enum) {
    string: []const u8,
    string_value: StringValue,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inline completion options used during static or dynamic registration.
pub const InlineCompletionRegistrationOptions = struct {
    work_done_progress: ?bool = null,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for the `workspace/textDocumentContent` request.
pub const TextDocumentContentParams = struct {
    /// The uri of the text document.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Result of the `workspace/textDocumentContent` request.
pub const TextDocumentContentResult = struct {
    /// The text content of the text document. Please note, that the content of
    /// any subsequent open notifications for the text document might differ
    /// from the returned content due to whitespace and line ending
    /// normalizations done on the client
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Text document content provider registration options.
pub const TextDocumentContentRegistrationOptions = struct {
    /// The schemes for which the server provides content.
    schemes: []const []const u8,
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for the `workspace/textDocumentContent/refresh` request.
pub const TextDocumentContentRefreshParams = struct {
    /// The uri of the text document to refresh.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const RegistrationParams = struct {
    registrations: []const Registration,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const UnregistrationParams = struct {
    unregisterations: []const Unregistration,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InitializeParams = struct {
    /// The process Id of the parent process that started
    /// the server.
    ///
    /// Is `null` if the process has not been started by another process.
    /// If the parent process is not alive then the server should exit.
    process_id: ?i32,
    /// Information about the client
    client_info: ?ClientInfo = null,
    /// The locale the client is currently showing the user interface
    /// in. This must not necessarily be the locale of the operating
    /// system.
    ///
    /// Uses IETF language tags as the value's syntax
    /// (See https://en.wikipedia.org/wiki/IETF_language_tag)
    locale: ?[]const u8 = null,
    /// The rootPath of the workspace. Is null
    /// if no folder is open.
    ///
    /// The protocol has deprecated it: in favour of rootUri.
    root_path: ??[]const u8 = null,
    /// The rootUri of the workspace. Is null if no
    /// folder is open. If both `rootPath` and `rootUri` are set
    /// `rootUri` wins.
    ///
    /// The protocol has deprecated it: in favour of workspaceFolders.
    root_uri: ?DocumentUri,
    /// The capabilities provided by the client (editor or tool)
    capabilities: ClientCapabilities,
    /// User provided initialization options.
    initialization_options: ?LspAny = null,
    /// The initial trace setting. If omitted trace is disabled ('off').
    trace: ?TraceValue = null,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// The workspace folders configured in the client when the server starts.
    ///
    /// This property is only available if the client supports workspace folders.
    /// It can be `null` if the client supports workspace folders but none are
    /// configured.
    workspace_folders: ??[]const WorkspaceFolder = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .process_id = .{
            .codec = fields.OrNull,
        },
        .root_path = .{
            .codec = fields.LeftOutOrNull([]const u8),
            .omit_if = fields.LeftOutOrNull([]const u8).isLeftOut,
        },
        .root_uri = .{
            .codec = fields.OrNull,
        },
        .workspace_folders = .{
            .codec = fields.LeftOutOrNull([]const WorkspaceFolder),
            .omit_if = fields.LeftOutOrNull([]const WorkspaceFolder).isLeftOut,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The result returned from an initialize request.
pub const InitializeResult = struct {
    /// The capabilities the language server provides.
    capabilities: ServerCapabilities,
    /// Information about the server.
    server_info: ?ServerInfo = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The data type of the ResponseError if the
/// initialize request fails.
pub const InitializeError = struct {
    /// Indicates whether the client execute the following retry logic:
    /// (1) show the message provided by the ResponseError to the user
    /// (2) user selects retry or cancel
    /// (3) if user selected retry the initialize method is sent again.
    retry: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InitializedParams = struct {
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a change configuration notification.
pub const DidChangeConfigurationParams = struct {
    /// The actual changed settings
    settings: LspAny,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DidChangeConfigurationRegistrationOptions = struct {
    section: ?DidChangeConfigurationRegistrationOptionsSection = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DidChangeConfigurationRegistrationOptionsSection = union(enum) {
    string: []const u8,
    string_array: []const []const u8,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a notification message.
pub const ShowMessageParams = struct {
    /// The message type. See MessageType
    type: MessageType,
    /// The actual message.
    message: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ShowMessageRequestParams = struct {
    /// The message type. See MessageType
    type: MessageType,
    /// The actual message.
    message: []const u8,
    /// The message action items to present.
    actions: ?[]const MessageActionItem = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const MessageActionItem = struct {
    /// A short title like 'Retry', 'Open Log' etc.
    title: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The log message parameters.
pub const LogMessageParams = struct {
    /// The message type. See MessageType
    type: MessageType,
    /// The actual message.
    message: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in an open text document notification
pub const DidOpenTextDocumentParams = struct {
    /// The document that was opened.
    text_document: TextDocumentItem,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// General text document registration options.
pub const TextDocumentRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The change text document notification's parameters.
pub const DidChangeTextDocumentParams = struct {
    /// The document that did change. The version number points
    /// to the version after all provided content changes have
    /// been applied.
    text_document: VersionedTextDocumentIdentifier,
    /// The actual content changes. The content changes describe single state changes
    /// to the document. So if there are two content changes c1 (at array index 0) and
    /// c2 (at array index 1) for a document in state S then c1 moves the document from
    /// S to S' and c2 from S' to S''. So c1 is computed on the state S and c2 is computed
    /// on the state S'.
    ///
    /// To mirror the content of a document using change events use the following approach:
    /// - start with the same initial content
    /// - apply the 'textDocument/didChange' notifications in the order you receive them.
    /// - apply the `TextDocumentContentChangeEvent`s in a single notification in the order
    ///   you receive them.
    content_changes: []const TextDocumentContentChangeEvent,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describe options to be used when registered for text document change events.
pub const TextDocumentChangeRegistrationOptions = struct {
    /// How documents are synced to the server.
    sync_kind: TextDocumentSyncKind,
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in a close text document notification
pub const DidCloseTextDocumentParams = struct {
    /// The document that was closed.
    text_document: TextDocumentIdentifier,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in a save text document notification
pub const DidSaveTextDocumentParams = struct {
    /// The document that was saved.
    text_document: TextDocumentIdentifier,
    /// Optional the content when saved. Depends on the includeText value
    /// when the save notification was requested.
    text: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Save registration options.
pub const TextDocumentSaveRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// The client is supposed to include the content on save.
    include_text: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters sent in a will save text document notification.
pub const WillSaveTextDocumentParams = struct {
    /// The document that will be saved.
    text_document: TextDocumentIdentifier,
    /// The 'TextDocumentSaveReason'.
    reason: TextDocumentSaveReason,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A text edit applicable to a text document.
pub const TextEdit = struct {
    /// The range of the text document to be manipulated. To insert
    /// text into a document create a range where start === end.
    range: Range,
    /// The string to be inserted. For delete operations use an
    /// empty string.
    new_text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The watched files change notification's parameters.
pub const DidChangeWatchedFilesParams = struct {
    /// The actual file events.
    changes: []const FileEvent,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describe options to be used when registered for text document change events.
pub const DidChangeWatchedFilesRegistrationOptions = struct {
    /// The watchers to register.
    watchers: []const FileSystemWatcher,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The publish diagnostic notification's parameters.
pub const PublishDiagnosticsParams = struct {
    /// The URI for which diagnostic information is reported.
    uri: DocumentUri,
    /// Optional the version number of the document the diagnostics are published for.
    version: ?i32 = null,
    /// An array of diagnostic information items.
    diagnostics: []const Diagnostic,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Completion parameters
pub const CompletionParams = struct {
    /// The completion context. This is only available it the client specifies
    /// to send this using the client capability `textDocument.completion.contextSupport === true`
    context: ?CompletionContext = null,
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A completion item represents a text snippet that is
/// proposed to complete text that is being typed.
pub const CompletionItem = struct {
    /// The label of this completion item.
    ///
    /// The label property is also by default the text that
    /// is inserted when selecting this completion.
    ///
    /// If label details are provided the label itself should
    /// be an unqualified name of the completion item.
    label: []const u8,
    /// Additional details for the label
    label_details: ?CompletionItemLabelDetails = null,
    /// The kind of this completion item. Based of the kind
    /// an icon is chosen by the editor.
    kind: ?CompletionItemKind = null,
    /// Tags for this completion item.
    tags: ?[]const CompletionItemTag = null,
    /// A human-readable string with additional information
    /// about this item, like type or symbol information.
    detail: ?[]const u8 = null,
    /// A human-readable string that represents a doc-comment.
    documentation: ?CompletionItemDocumentation = null,
    /// Indicates if this item is deprecated.
    /// The protocol has deprecated it: Use `tags` instead.
    deprecated: ?bool = null,
    /// Select this item when showing.
    ///
    /// *Note* that only one completion item can be selected and that the
    /// tool / client decides which item that is. The rule is that the *first*
    /// item of those that match best is selected.
    preselect: ?bool = null,
    /// A string that should be used when comparing this item
    /// with other items. When `falsy` the label
    /// is used.
    sort_text: ?[]const u8 = null,
    /// A string that should be used when filtering a set of
    /// completion items. When `falsy` the label
    /// is used.
    filter_text: ?[]const u8 = null,
    /// A string that should be inserted into a document when selecting
    /// this completion. When `falsy` the label
    /// is used.
    ///
    /// The `insertText` is subject to interpretation by the client side.
    /// Some tools might not take the string literally. For example
    /// VS Code when code complete is requested in this example
    /// `con<cursor position>` and a completion item with an `insertText` of
    /// `console` is provided it will only insert `sole`. Therefore it is
    /// recommended to use `textEdit` instead since it avoids additional client
    /// side interpretation.
    insert_text: ?[]const u8 = null,
    /// The format of the insert text. The format applies to both the
    /// `insertText` property and the `newText` property of a provided
    /// `textEdit`. If omitted defaults to `InsertTextFormat.PlainText`.
    ///
    /// Please note that the insertTextFormat doesn't apply to
    /// `additionalTextEdits`.
    insert_text_format: ?InsertTextFormat = null,
    /// How whitespace and indentation is handled during completion
    /// item insertion. If not provided the clients default value depends on
    /// the `textDocument.completion.insertTextMode` client capability.
    insert_text_mode: ?InsertTextMode = null,
    /// An edit which is applied to a document when selecting
    /// this completion. When an edit is provided the value of
    /// insertText is ignored.
    ///
    /// Most editors support two different operations when accepting a completion
    /// item. One is to insert a completion text and the other is to replace an
    /// existing text with a completion text. Since this can usually not be
    /// predetermined by a server it can report both ranges. Clients need to
    /// signal support for `InsertReplaceEdits` via the
    /// `textDocument.completion.insertReplaceSupport` client capability
    /// property.
    ///
    /// *Note 1:* The text edit's range as well as both ranges from an insert
    /// replace edit must be a [single line] and they must contain the position
    /// at which completion has been requested.
    /// *Note 2:* If an `InsertReplaceEdit` is returned the edit's insert range
    /// must be a prefix of the edit's replace range, that means it must be
    /// contained and starting at the same position.
    text_edit: ?CompletionItemTextEdit = null,
    /// The edit text used if the completion item is part of a CompletionList and
    /// CompletionList defines an item default for the text edit range.
    ///
    /// Clients will only honor this property if they opt into completion list
    /// item defaults using the capability `completionList.itemDefaults`.
    ///
    /// If not provided and a list's default range is provided the label
    /// property is used as a text.
    text_edit_text: ?[]const u8 = null,
    /// An optional array of additional text edits that are applied when
    /// selecting this completion. Edits must not overlap (including the same insert position)
    /// with the main edit nor with themselves.
    ///
    /// Additional text edits should be used to change text unrelated to the current cursor position
    /// (for example adding an import statement at the top of the file if the completion item will
    /// insert an unqualified type).
    additional_text_edits: ?[]const TextEdit = null,
    /// An optional set of characters that when pressed while this completion is active will accept it first and
    /// then type that character. *Note* that all commit characters should have `length=1` and that superfluous
    /// characters will be ignored.
    commit_characters: ?[]const []const u8 = null,
    /// An optional command that is executed *after* inserting this completion. *Note* that
    /// additional modifications to the current document should be described with the
    /// additionalTextEdits-property.
    command: ?Command = null,
    /// A data entry field that is preserved on a completion item between a
    /// CompletionRequest and a CompletionResolveRequest.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CompletionItemTextEdit = union(enum) {
    text_edit: TextEdit,
    insert_replace_edit: InsertReplaceEdit,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CompletionItemDocumentation = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a collection of completion items to be presented
/// in the editor.
pub const CompletionList = struct {
    /// This list it not complete. Further typing results in recomputing this list.
    ///
    /// Recomputed lists have all their items replaced (not appended) in the
    /// incomplete completion sessions.
    is_incomplete: bool,
    /// In many cases the items of an actual completion result share the same
    /// value for properties like `commitCharacters` or the range of a text
    /// edit. A completion list can therefore define item defaults which will
    /// be used if a completion item itself doesn't specify the value.
    ///
    /// If a completion list specifies a default value and a completion item
    /// also specifies a corresponding value, the rules for combining these are
    /// defined by `applyKinds` (if the client supports it), defaulting to
    /// ApplyKind.Replace.
    ///
    /// Servers are only allowed to return default values if the client
    /// signals support for this via the `completionList.itemDefaults`
    /// capability.
    item_defaults: ?CompletionItemDefaults = null,
    /// Specifies how fields from a completion item should be combined with those
    /// from `completionList.itemDefaults`.
    ///
    /// If unspecified, all fields will be treated as ApplyKind.Replace.
    ///
    /// If a field's value is ApplyKind.Replace, the value from a completion item
    /// (if provided and not `null`) will always be used instead of the value
    /// from `completionItem.itemDefaults`.
    ///
    /// If a field's value is ApplyKind.Merge, the values will be merged using
    /// the rules defined against each field below.
    ///
    /// Servers are only allowed to return `applyKind` if the client
    /// signals support for this via the `completionList.applyKindSupport`
    /// capability.
    apply_kind: ?CompletionItemApplyKinds = null,
    /// The completion items.
    items: []const CompletionItem,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a CompletionRequest.
pub const CompletionRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// Most tools trigger completion request automatically without explicitly requesting
    /// it using a keyboard shortcut (e.g. Ctrl+Space). Typically they do so when the user
    /// starts to type an identifier. For example if the user types `c` in a JavaScript file
    /// code complete will automatically pop up present `console` besides others as a
    /// completion item. Characters that make up identifiers don't need to be listed here.
    ///
    /// If code complete should automatically be trigger on characters not being valid inside
    /// an identifier (for example `.` in JavaScript) list them in `triggerCharacters`.
    trigger_characters: ?[]const []const u8 = null,
    /// The list of all possible characters that commit a completion. This field can be used
    /// if clients don't support individual commit characters per completion item. See
    /// `ClientCapabilities.textDocument.completion.completionItem.commitCharactersSupport`
    ///
    /// If a server provides both `allCommitCharacters` and commit characters on an individual
    /// completion item the ones on the completion item win.
    all_commit_characters: ?[]const []const u8 = null,
    /// The server provides support to resolve additional
    /// information for a completion item.
    resolve_provider: ?bool = null,
    /// The server supports the following `CompletionItem` specific
    /// capabilities.
    completion_item: ?ServerCompletionItemOptions = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a HoverRequest.
pub const HoverParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The result of a hover request.
pub const Hover = struct {
    /// The hover's content
    contents: HoverContents,
    /// An optional range inside the text document that is used to
    /// visualize the hover, e.g. by changing the background color.
    range: ?Range = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const HoverContents = union(enum) {
    markup_content: MarkupContent,
    marked_string: MarkedString,
    marked_string_array: []const MarkedString,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a HoverRequest.
pub const HoverRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a SignatureHelpRequest.
pub const SignatureHelpParams = struct {
    /// The signature help context. This is only available if the client specifies
    /// to send this using the client capability `textDocument.signatureHelp.contextSupport === true`
    context: ?SignatureHelpContext = null,
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Signature help represents the signature of something
/// callable. There can be multiple signature but only one
/// active and only one active parameter.
pub const SignatureHelp = struct {
    /// One or more signatures.
    signatures: []const SignatureInformation,
    /// The active signature. If omitted or the value lies outside the
    /// range of `signatures` the value defaults to zero or is ignored if
    /// the `SignatureHelp` has no signatures.
    ///
    /// Whenever possible implementors should make an active decision about
    /// the active signature and shouldn't rely on a default value.
    ///
    /// In future version of the protocol this property might become
    /// mandatory to better express this.
    active_signature: ?u32 = null,
    /// The active parameter of the active signature.
    ///
    /// If `null`, no parameter of the signature is active (for example a named
    /// argument that does not match any declared parameters). This is only valid
    /// if the client specifies the client capability
    /// `textDocument.signatureHelp.noActiveParameterSupport === true`
    ///
    /// If omitted or the value lies outside the range of
    /// `signatures[activeSignature].parameters` defaults to 0 if the active
    /// signature has parameters.
    ///
    /// If the active signature has no parameters it is ignored.
    ///
    /// In future version of the protocol this property might become
    /// mandatory (but still nullable) to better express the active parameter if
    /// the active signature does have any.
    ///
    /// Since version 3.16.0 the `SignatureInformation` itself provides a
    /// `activeParameter` property and it should be used instead of this one.
    active_parameter: ??u32 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .active_parameter = .{
            .codec = fields.LeftOutOrNull(u32),
            .omit_if = fields.LeftOutOrNull(u32).isLeftOut,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a SignatureHelpRequest.
pub const SignatureHelpRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// List of characters that trigger signature help automatically.
    trigger_characters: ?[]const []const u8 = null,
    /// List of characters that re-trigger signature help.
    ///
    /// These trigger characters are only active when signature help is already showing. All trigger characters
    /// are also counted as re-trigger characters.
    retrigger_characters: ?[]const []const u8 = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a DefinitionRequest.
pub const DefinitionParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DefinitionRequest.
pub const DefinitionRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a ReferencesRequest.
pub const ReferenceParams = struct {
    context: ReferenceContext,
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a ReferencesRequest.
pub const ReferenceRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a DocumentHighlightRequest.
pub const DocumentHighlightParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document highlight is a range inside a text document which deserves
/// special attention. Usually a document highlight is visualized by changing
/// the background color of its range.
pub const DocumentHighlight = struct {
    /// The range this highlight applies to.
    range: Range,
    /// The highlight kind, default is text.
    kind: ?DocumentHighlightKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentHighlightRequest.
pub const DocumentHighlightRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Parameters for a DocumentSymbolRequest.
pub const DocumentSymbolParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents information about programming constructs like variables, classes,
/// interfaces etc.
pub const SymbolInformation = struct {
    /// Indicates if this symbol is deprecated.
    ///
    /// The protocol has deprecated it: Use tags instead
    deprecated: ?bool = null,
    /// The location of this symbol. The location's range is used by a tool
    /// to reveal the location in the editor. If the symbol is selected in the
    /// tool the range's start information is used to position the cursor. So
    /// the range usually spans more than the actual symbol's name and does
    /// normally include things like visibility modifiers.
    ///
    /// The range doesn't have to denote a node range in the sense of an abstract
    /// syntax tree. It can therefore not be used to re-construct a hierarchy of
    /// the symbols.
    location: Location,
    /// The name of this symbol.
    name: []const u8,
    /// The kind of this symbol.
    kind: SymbolKind,
    /// Tags for this symbol.
    tags: ?[]const SymbolTag = null,
    /// The name of the symbol containing this symbol. This information is for
    /// user interface purposes (e.g. to render a qualifier in the user interface
    /// if necessary). It can't be used to re-infer a hierarchy for the document
    /// symbols.
    container_name: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents programming constructs like variables, classes, interfaces etc.
/// that appear in a document. Document symbols can be hierarchical and they
/// have two ranges: one that encloses its definition and one that points to
/// its most interesting range, e.g. the range of an identifier.
pub const DocumentSymbol = struct {
    /// The name of this symbol. Will be displayed in the user interface and therefore must not be
    /// an empty string or a string only consisting of white spaces.
    name: []const u8,
    /// More detail for this symbol, e.g the signature of a function.
    detail: ?[]const u8 = null,
    /// The kind of this symbol.
    kind: SymbolKind,
    /// Tags for this document symbol.
    tags: ?[]const SymbolTag = null,
    /// Indicates if this symbol is deprecated.
    ///
    /// The protocol has deprecated it: Use tags instead
    deprecated: ?bool = null,
    /// The range enclosing this symbol not including leading/trailing whitespace but everything else
    /// like comments. This information is typically used to determine if the clients cursor is
    /// inside the symbol to reveal in the symbol in the UI.
    range: Range,
    /// The range that should be selected and revealed when this symbol is being picked, e.g the name of a function.
    /// Must be contained by the `range`.
    selection_range: Range,
    /// Children of this symbol, e.g. properties of a class.
    children: ?[]const DocumentSymbol = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentSymbolRequest.
pub const DocumentSymbolRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// A human-readable string that is shown when multiple outlines trees
    /// are shown for the same document.
    label: ?[]const u8 = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a CodeActionRequest.
pub const CodeActionParams = struct {
    /// The document in which the command was invoked.
    text_document: TextDocumentIdentifier,
    /// The range for which the command was invoked.
    range: Range,
    /// Context carrying additional information.
    context: CodeActionContext,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a reference to a command. Provides a title which
/// will be used to represent a command in the UI and, optionally,
/// an array of arguments which will be passed to the command handler
/// function when invoked.
pub const Command = struct {
    /// Title of the command, like `save`.
    title: []const u8,
    /// An optional tooltip.
    tooltip: ?[]const u8 = null,
    /// The identifier of the actual command handler.
    command: []const u8,
    /// Arguments that the command handler should be
    /// invoked with.
    arguments: ?[]const LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A code action represents a change that can be performed in code, e.g. to fix a problem or
/// to refactor code.
///
/// A CodeAction must set either `edit` and/or a `command`. If both are supplied, the `edit` is applied first, then the `command` is executed.
pub const CodeAction = struct {
    /// A short, human-readable, title for this code action.
    title: []const u8,
    /// The kind of the code action.
    ///
    /// Used to filter code actions.
    kind: ?CodeActionKind = null,
    /// The diagnostics that this code action resolves.
    diagnostics: ?[]const Diagnostic = null,
    /// Marks this as a preferred action. Preferred actions are used by the `auto fix` command and can be targeted
    /// by keybindings.
    ///
    /// A quick fix should be marked preferred if it properly addresses the underlying error.
    /// A refactoring should be marked preferred if it is the most reasonable choice of actions to take.
    is_preferred: ?bool = null,
    /// Marks that the code action cannot currently be applied.
    ///
    /// Clients should follow the following guidelines regarding disabled code actions:
    ///
    ///   - Disabled code actions are not shown in automatic [lightbulbs](https://code.visualstudio.com/docs/editor/editingevolved#_code-action)
    ///     code action menus.
    ///
    ///   - Disabled actions are shown as faded out in the code action menu when the user requests a more specific type
    ///     of code action, such as refactorings.
    ///
    ///   - If the user has a [keybinding](https://code.visualstudio.com/docs/editor/refactoring#_keybindings-for-code-actions)
    ///     that auto applies a code action and only disabled code actions are returned, the client should show the user an
    ///     error message with `reason` in the editor.
    disabled: ?CodeActionDisabled = null,
    /// The workspace edit this code action performs.
    edit: ?WorkspaceEdit = null,
    /// A command this code action executes. If a code action
    /// provides an edit and a command, first the edit is
    /// executed and then the command.
    command: ?Command = null,
    /// A data entry field that is preserved on a code action between
    /// a `textDocument/codeAction` and a `codeAction/resolve` request.
    data: ?LspAny = null,
    /// Tags for this code action.
    tags: ?[]const CodeActionTag = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a CodeActionRequest.
pub const CodeActionRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// CodeActionKinds that this server may return.
    ///
    /// The list of kinds may be generic, such as `CodeActionKind.Refactor`, or the server
    /// may list out every specific kind they provide.
    code_action_kinds: ?[]const CodeActionKind = null,
    /// Static documentation for a class of code actions.
    ///
    /// Documentation from the provider should be shown in the code actions menu if either:
    ///
    /// - Code actions of `kind` are requested by the editor. In this case, the editor will show the documentation that
    ///   most closely matches the requested code action kind. For example, if a provider has documentation for
    ///   both `Refactor` and `RefactorExtract`, when the user requests code actions for `RefactorExtract`,
    ///   the editor will use the documentation for `RefactorExtract` instead of the documentation for `Refactor`.
    ///
    /// - Any code actions of `kind` are returned by the provider.
    ///
    /// At most one documentation entry should be shown per provider.
    documentation: ?[]const CodeActionKindDocumentation = null,
    /// The server provides support to resolve additional
    /// information for a code action.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a WorkspaceSymbolRequest.
pub const WorkspaceSymbolParams = struct {
    /// A query string to filter symbols by. Clients may send an empty
    /// string here to request all symbols.
    ///
    /// The `query`-parameter should be interpreted in a *relaxed way* as editors
    /// will apply their own highlighting and scoring on the results. A good rule
    /// of thumb is to match case-insensitive and to simply check that the
    /// characters of *query* appear in their order in a candidate symbol.
    /// Servers shouldn't use prefix, substring, or similar strict matching.
    query: []const u8,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A special workspace symbol that supports locations without a range.
///
/// See also SymbolInformation.
pub const WorkspaceSymbol = struct {
    /// The location of the symbol. Whether a server is allowed to
    /// return a location without a range depends on the client
    /// capability `workspace.symbol.resolveSupport`.
    ///
    /// See SymbolInformation#location for more details.
    location: WorkspaceSymbolLocation,
    /// A data entry field that is preserved on a workspace symbol between a
    /// workspace symbol request and a workspace symbol resolve request.
    data: ?LspAny = null,
    /// The name of this symbol.
    name: []const u8,
    /// The kind of this symbol.
    kind: SymbolKind,
    /// Tags for this symbol.
    tags: ?[]const SymbolTag = null,
    /// The name of the symbol containing this symbol. This information is for
    /// user interface purposes (e.g. to render a qualifier in the user interface
    /// if necessary). It can't be used to re-infer a hierarchy for the document
    /// symbols.
    container_name: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceSymbolLocation = union(enum) {
    location: Location,
    location_uri_only: LocationUriOnly,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        location: Location,
        not_range: fields.Has("range"),
        location_uri_only: LocationUriOnly,

        pub const strand = .{ .untagged = true };
    };
};

/// Registration options for a WorkspaceSymbolRequest.
pub const WorkspaceSymbolRegistrationOptions = struct {
    /// The server provides support to resolve additional
    /// information for a workspace symbol.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a CodeLensRequest.
pub const CodeLensParams = struct {
    /// The document to request code lens for.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A code lens represents a command that should be shown along with
/// source text, like the number of references, a way to run tests, etc.
///
/// A code lens is _unresolved_ when no command is associated to it. For performance
/// reasons the creation of a code lens and resolving should be done in two stages.
pub const CodeLens = struct {
    /// The range in which this code lens is valid. Should only span a single line.
    range: Range,
    /// The command this code lens represents.
    command: ?Command = null,
    /// A data entry field that is preserved on a code lens item between
    /// a CodeLensRequest and a CodeLensResolveRequest
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a CodeLensRequest.
pub const CodeLensRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// Code lens has a resolve provider as well.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a DocumentLinkRequest.
pub const DocumentLinkParams = struct {
    /// The document to provide document links for.
    text_document: TextDocumentIdentifier,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document link is a range in a text document that links to an internal or external resource, like another
/// text document or a web site.
pub const DocumentLink = struct {
    /// The range this link applies to.
    range: Range,
    /// The uri this link points to. If missing a resolve request is sent later.
    target: ?Uri = null,
    /// The tooltip text when you hover over this link.
    ///
    /// If a tooltip is provided, is will be displayed in a string that includes instructions on how to
    /// trigger the link, such as `{0} (ctrl + click)`. The specific instructions vary depending on OS,
    /// user settings, and localization.
    tooltip: ?[]const u8 = null,
    /// A data entry field that is preserved on a document link between a
    /// DocumentLinkRequest and a DocumentLinkResolveRequest.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentLinkRequest.
pub const DocumentLinkRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// Document links have a resolve provider as well.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a DocumentFormattingRequest.
pub const DocumentFormattingParams = struct {
    /// The document to format.
    text_document: TextDocumentIdentifier,
    /// The format options.
    options: FormattingOptions,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentFormattingRequest.
pub const DocumentFormattingRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a DocumentRangeFormattingRequest.
pub const DocumentRangeFormattingParams = struct {
    /// The document to format.
    text_document: TextDocumentIdentifier,
    /// The range to format
    range: Range,
    /// The format options
    options: FormattingOptions,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentRangeFormattingRequest.
pub const DocumentRangeFormattingRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// Whether the server supports formatting multiple ranges at once.
    ranges_support: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a DocumentRangesFormattingRequest.
pub const DocumentRangesFormattingParams = struct {
    /// The document to format.
    text_document: TextDocumentIdentifier,
    /// The ranges to format
    ranges: []const Range,
    /// The format options
    options: FormattingOptions,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a DocumentOnTypeFormattingRequest.
pub const DocumentOnTypeFormattingParams = struct {
    /// The document to format.
    text_document: TextDocumentIdentifier,
    /// The position around which the on type formatting should happen.
    /// This is not necessarily the exact position where the character denoted
    /// by the property `ch` got typed.
    position: Position,
    /// The character that has been typed that triggered the formatting
    /// on type request. That is not necessarily the last character that
    /// got inserted into the document since the client could auto insert
    /// characters as well (e.g. like automatic brace completion).
    ch: []const u8,
    /// The formatting options.
    options: FormattingOptions,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a DocumentOnTypeFormattingRequest.
pub const DocumentOnTypeFormattingRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// A character on which formatting should be triggered, like `{`.
    first_trigger_character: []const u8,
    /// More trigger characters.
    more_trigger_character: ?[]const []const u8 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a RenameRequest.
pub const RenameParams = struct {
    /// The new name of the symbol. If the given name is not valid the
    /// request must return a ResponseError with an
    /// appropriate message set.
    new_name: []const u8,
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a RenameRequest.
pub const RenameRegistrationOptions = struct {
    /// A document selector to identify the scope of the registration. If set to null
    /// the document selector provided on the client side will be used.
    document_selector: ?DocumentSelector,
    /// Renames should be checked and tested before being executed.
    prepare_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .document_selector = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const PrepareRenameParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters of a ExecuteCommandRequest.
pub const ExecuteCommandParams = struct {
    /// The identifier of the actual command handler.
    command: []const u8,
    /// Arguments that the command should be invoked with.
    arguments: ?[]const LspAny = null,
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Registration options for a ExecuteCommandRequest.
pub const ExecuteCommandRegistrationOptions = struct {
    /// The commands to be executed on the server
    commands: []const []const u8,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The parameters passed via an apply workspace edit request.
pub const ApplyWorkspaceEditParams = struct {
    /// An optional label of the workspace edit. This label is
    /// presented in the user interface for example on an undo
    /// stack to undo the workspace edit.
    label: ?[]const u8 = null,
    /// The edits to apply.
    edit: WorkspaceEdit,
    /// Additional data about the edit.
    metadata: ?WorkspaceEditMetadata = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The result returned from the apply workspace edit request.
pub const ApplyWorkspaceEditResult = struct {
    /// Indicates whether the edit was applied or not.
    applied: bool,
    /// An optional textual description for why the edit was not applied.
    /// This may be used by the server for diagnostic logging or to provide
    /// a suitable error for a request that triggered the edit.
    failure_reason: ?[]const u8 = null,
    /// Depending on the client's failure handling strategy `failedChange` might
    /// contain the index of the change that failed. This property is only available
    /// if the client signals a `failureHandlingStrategy` in its client capabilities.
    failed_change: ?u32 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressBegin = struct {
    kind: enum { begin } = .begin,
    /// Mandatory title of the progress operation. Used to briefly inform about
    /// the kind of operation being performed.
    ///
    /// Examples: "Indexing" or "Linking dependencies".
    title: []const u8,
    /// Controls if a cancel button should show to allow the user to cancel the
    /// long running operation. Clients that don't support cancellation are allowed
    /// to ignore the setting.
    cancellable: ?bool = null,
    /// Optional, more detailed associated progress message. Contains
    /// complementary information to the `title`.
    ///
    /// Examples: "3/25 files", "project/src/module2", "node_modules/some_dep".
    /// If unset, the previous progress message (if any) is still valid.
    message: ?[]const u8 = null,
    /// Optional progress percentage to display (value 100 is considered 100%).
    /// If not provided infinite progress is assumed and clients are allowed
    /// to ignore the `percentage` value in subsequent in report notifications.
    ///
    /// The value should be steadily rising. Clients are free to ignore values
    /// that are not following this rule. The value range is [0, 100].
    percentage: ?u32 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressReport = struct {
    kind: enum { report } = .report,
    /// Controls enablement state of a cancel button.
    ///
    /// Clients that don't support cancellation or don't support controlling the button's
    /// enablement state are allowed to ignore the property.
    cancellable: ?bool = null,
    /// Optional, more detailed associated progress message. Contains
    /// complementary information to the `title`.
    ///
    /// Examples: "3/25 files", "project/src/module2", "node_modules/some_dep".
    /// If unset, the previous progress message (if any) is still valid.
    message: ?[]const u8 = null,
    /// Optional progress percentage to display (value 100 is considered 100%).
    /// If not provided infinite progress is assumed and clients are allowed
    /// to ignore the `percentage` value in subsequent in report notifications.
    ///
    /// The value should be steadily rising. Clients are free to ignore values
    /// that are not following this rule. The value range is [0, 100]
    percentage: ?u32 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressEnd = struct {
    kind: enum { end } = .end,
    /// Optional, a final message indicating to for example indicate the outcome
    /// of the operation.
    message: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SetTraceParams = struct {
    value: TraceValue,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const LogTraceParams = struct {
    message: []const u8,
    verbose: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CancelParams = struct {
    /// The request id to cancel.
    id: CancelParamsId,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CancelParamsId = union(enum) {
    integer: i32,
    string: []const u8,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ProgressParams = struct {
    /// The progress token provided by the client or server.
    token: ProgressToken,
    /// The progress data.
    value: LspAny,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A parameter literal used in requests to pass a text document and a position inside that
/// document.
pub const TextDocumentPositionParams = struct {
    /// The text document.
    text_document: TextDocumentIdentifier,
    /// The position inside the text document.
    position: Position,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressParams = struct {
    /// An optional token that a server can use to report work done progress.
    work_done_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const PartialResultParams = struct {
    /// An optional token that a server can use to report partial results (e.g. streaming) to
    /// the client.
    partial_result_token: ?ProgressToken = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents the connection of two locations. Provides additional metadata over normal locations,
/// including an origin range.
pub const LocationLink = struct {
    /// Span of the origin of this link.
    ///
    /// Used as the underlined span for mouse interaction. Defaults to the word range at
    /// the definition position.
    origin_selection_range: ?Range = null,
    /// The target resource identifier of this link.
    target_uri: DocumentUri,
    /// The full target range of this link. If the target for example is a symbol then target range is the
    /// range enclosing this symbol not including leading/trailing whitespace but everything else
    /// like comments. This information is typically used to highlight the range in the editor.
    target_range: Range,
    /// The range that should be selected and revealed when this link is being followed, e.g the name of a function.
    /// Must be contained by the `targetRange`. See also `DocumentSymbol#range`
    target_selection_range: Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A range in a text document expressed as (zero-based) start and end positions.
///
/// If you want to specify a range that contains a line including the line ending
/// character(s) then use an end position denoting the start of the next line.
/// For example:
/// ```ts
/// {
///     start: { line: 5, character: 23 }
///     end : { line 6, character : 0 }
/// }
/// ```
pub const Range = struct {
    /// The range's start position.
    start: Position,
    /// The range's end position.
    end: Position,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ImplementationOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Static registration options to be returned in the initialize
/// request.
pub const StaticRegistrationOptions = struct {
    /// The id used to register the request. The id can be used to deregister
    /// the request again. See also Registration#id.
    id: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeDefinitionOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The workspace folder change event.
pub const WorkspaceFoldersChangeEvent = struct {
    /// The array of added workspace folders
    added: []const WorkspaceFolder,
    /// The array of the removed workspace folders
    removed: []const WorkspaceFolder,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ConfigurationItem = struct {
    /// The scope to get the configuration section for.
    scope_uri: ?Uri = null,
    /// The configuration section asked for.
    section: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A literal to identify a text document in the client.
pub const TextDocumentIdentifier = struct {
    /// The text document's uri.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a color in RGBA space.
pub const Color = struct {
    /// The red component of this color in the range [0-1].
    red: f64,
    /// The green component of this color in the range [0-1].
    green: f64,
    /// The blue component of this color in the range [0-1].
    blue: f64,
    /// The alpha component of this color in the range [0-1].
    alpha: f64,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DocumentColorOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const FoldingRangeOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DeclarationOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Position in a text document expressed as zero-based line and character
/// offset. Prior to 3.17 the offsets were always based on a UTF-16 string
/// representation. So a string of the form `a𐐀b` the character offset of the
/// character `a` is 0, the character offset of `𐐀` is 1 and the character
/// offset of b is 3 since `𐐀` is represented using two code units in UTF-16.
/// Since 3.17 clients and servers can agree on a different string encoding
/// representation (e.g. UTF-8). The client announces it's supported encoding
/// via the client capability [`general.positionEncodings`](https://microsoft.github.io/language-server-protocol/specifications/specification-current/#clientCapabilities).
/// The value is an array of position encodings the client supports, with
/// decreasing preference (e.g. the encoding at index `0` is the most preferred
/// one). To stay backwards compatible the only mandatory encoding is UTF-16
/// represented via the string `utf-16`. The server can pick one of the
/// encodings offered by the client and signals that encoding back to the
/// client via the initialize result's property
/// [`capabilities.positionEncoding`](https://microsoft.github.io/language-server-protocol/specifications/specification-current/#serverCapabilities). If the string value
/// `utf-16` is missing from the client's capability `general.positionEncodings`
/// servers can safely assume that the client supports UTF-16. If the server
/// omits the position encoding in its initialize result the encoding defaults
/// to the string value `utf-16`. Implementation considerations: since the
/// conversion from one encoding into another requires the content of the
/// file / line the conversion is best done where the file is read which is
/// usually on the server side.
///
/// Positions are line end character agnostic. So you can not specify a position
/// that denotes `\r|\n` or `\n|` where `|` represents the character offset.
pub const Position = struct {
    /// Line position in a document (zero-based).
    line: u32,
    /// Character offset on a line in a document (zero-based).
    ///
    /// The meaning of this offset is determined by the negotiated
    /// `PositionEncodingKind`.
    character: u32,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SelectionRangeOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Call hierarchy options used during static registration.
pub const CallHierarchyOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensOptions = struct {
    /// The legend used by the server
    legend: SemanticTokensLegend,
    /// Server supports providing semantic tokens for a specific range
    /// of a document.
    range: ?SemanticTokensOptionsRange = null,
    /// Server supports providing semantic tokens for a full document.
    full: ?SemanticTokensOptionsFull = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensOptionsFull = union(enum) {
    boolean: bool,
    semantic_tokens_full_delta: SemanticTokensFullDelta,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensOptionsRange = union(enum) {
    boolean: bool,
    empty: struct {},

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensEdit = struct {
    /// The start offset of the edit.
    start: u32,
    /// The count of elements to remove.
    delete_count: u32,
    /// The elements to insert.
    data: ?[]const u32 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const LinkedEditingRangeOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents information on a file/folder create.
pub const FileCreate = struct {
    /// A URI for the location of the file/folder being created.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describes textual changes on a text document. A TextDocumentEdit describes all changes
/// on a document version Si and after they are applied move the document to version Si+1.
/// So the creator of a TextDocumentEdit doesn't need to sort the array of edits or do any
/// kind of ordering. However the edits must be non overlapping.
pub const TextDocumentEdit = struct {
    /// The text document to change.
    text_document: OptionalVersionedTextDocumentIdentifier,
    /// The edits to be applied.
    ///
    /// client capability.
    ///
    /// client capability.
    edits: []const TextDocumentEditEdits,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentEditEdits = union(enum) {
    annotated_text_edit: AnnotatedTextEdit,
    snippet_text_edit: SnippetTextEdit,
    text_edit: TextEdit,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        annotated_text_edit: AnnotatedTextEdit,
        snippet_text_edit: SnippetTextEdit,
        not_annotation_id: fields.Has("annotationId"),
        text_edit: TextEdit,

        pub const strand = .{ .untagged = true };
    };
};

/// Create file operation.
pub const CreateFile = struct {
    /// A create
    kind: enum { create } = .create,
    /// The resource to create.
    uri: DocumentUri,
    /// Additional options
    options: ?CreateFileOptions = null,
    /// An optional annotation identifier describing the operation.
    annotation_id: ?ChangeAnnotationIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Rename file operation
pub const RenameFile = struct {
    /// A rename
    kind: enum { rename } = .rename,
    /// The old (existing) location.
    old_uri: DocumentUri,
    /// The new location.
    new_uri: DocumentUri,
    /// Rename options.
    options: ?RenameFileOptions = null,
    /// An optional annotation identifier describing the operation.
    annotation_id: ?ChangeAnnotationIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Delete file operation
pub const DeleteFile = struct {
    /// A delete
    kind: enum { delete } = .delete,
    /// The file to delete.
    uri: DocumentUri,
    /// Delete options.
    options: ?DeleteFileOptions = null,
    /// An optional annotation identifier describing the operation.
    annotation_id: ?ChangeAnnotationIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Additional information that describes document changes.
pub const ChangeAnnotation = struct {
    /// A human-readable string describing the actual change. The string
    /// is rendered prominent in the user interface.
    label: []const u8,
    /// A flag which indicates that user confirmation is needed
    /// before applying the change.
    needs_confirmation: ?bool = null,
    /// A human-readable string which is rendered less prominent in
    /// the user interface.
    description: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A filter to describe in which file operation requests or notifications
/// the server is interested in receiving.
pub const FileOperationFilter = struct {
    /// A Uri scheme like `file` or `untitled`.
    scheme: ?[]const u8 = null,
    /// The actual file operation pattern.
    pattern: FileOperationPattern,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents information on a file/folder rename.
pub const FileRename = struct {
    /// A URI for the original location of the file/folder being renamed.
    old_uri: DocumentUri,
    /// A URI for the new location of the file/folder being renamed.
    new_uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents information on a file/folder delete.
pub const FileDelete = struct {
    /// A URI for the location of the file/folder being deleted.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const MonikerOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Type hierarchy options used during static registration.
pub const TypeHierarchyOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InlineValueContext = struct {
    /// The stack frame (as a DAP Id) where the execution has stopped.
    frame_id: i32,
    /// The document range where execution has stopped.
    /// Typically the end position of the range denotes the line where the inline values are shown.
    stopped_location: Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Returns inline value information as the complete text to be shown.
pub const InlineValueText = struct {
    /// The document range for which the inline value applies.
    range: Range,
    /// The text of the inline value.
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// To compute inline value through a variable lookup.
///
/// If only a range is specified, the variable name should
/// be extracted from the underlying document.
///
/// An optional variable name could be used to lookup instead
/// of the extracted name.
pub const InlineValueVariableLookup = struct {
    /// The document range for which the inline value applies.
    ///
    /// The range could be used to extract the variable name
    /// from the underlying document.
    range: Range,
    /// If specified the name of the variable to look up.
    variable_name: ?[]const u8 = null,
    /// How to perform the lookup.
    case_sensitive_lookup: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// To compute an inline value through an expression evaluation.
///
/// If only a range is specified, the expression should be
/// extracted from the underlying document.
///
/// An optional expression could be evaluated instead of
/// the extracted expression.
pub const InlineValueEvaluatableExpression = struct {
    /// The document range for which the inline value applies.
    ///
    /// The range could be used to extract the evaluatable expression
    /// from the underlying document.
    range: Range,
    /// If specified the expression could be evaluated instead.
    expression: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inline value options used during static registration.
pub const InlineValueOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An inlay hint label part allows for interactive and composite labels
/// of inlay hints.
pub const InlayHintLabelPart = struct {
    /// The value of this label part.
    value: []const u8,
    /// The tooltip text when you hover over this label part. Depending on
    /// the client capability `inlayHint.resolveSupport` clients might resolve
    /// this property late using the resolve request.
    tooltip: ?InlayHintLabelPartTooltip = null,
    /// An optional source code location that represents this
    /// label part.
    ///
    /// The editor will use this location for the hover and for code navigation
    /// features: This part will become a clickable link that resolves to the
    /// definition of the symbol at the given location (not necessarily the
    /// location itself), it shows the hover that shows at the given location,
    /// and it shows a context menu with further code navigation commands.
    ///
    /// Depending on the client capability `inlayHint.resolveSupport` clients
    /// might resolve this property late using the resolve request.
    location: ?Location = null,
    /// An optional command for this label part.
    ///
    /// Depending on the client capability `inlayHint.resolveSupport` clients
    /// might resolve this property late using the resolve request.
    command: ?Command = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const InlayHintLabelPartTooltip = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A `MarkupContent` literal represents a string value which content is interpreted base on its
/// kind flag. Currently the protocol supports `plaintext` and `markdown` as markup kinds.
///
/// If the kind is `markdown` then the value can contain fenced code blocks like in GitHub issues.
/// See https://help.github.com/articles/creating-and-highlighting-code-blocks/#syntax-highlighting
///
/// Here is an example how such a string can be constructed using JavaScript / TypeScript:
/// ```ts
/// let markdown: MarkdownContent = {
///  kind: MarkupKind.Markdown,
///  value: [
///    '# Header',
///    'Some text',
///    '```typescript',
///    'someCode();',
///    '```'
///  ].join('\n')
/// };
/// ```
///
/// *Please Note* that clients might sanitize the return markdown. A client could decide to
/// remove HTML from the markdown to avoid script execution.
pub const MarkupContent = struct {
    /// The type of the Markup
    kind: MarkupKind,
    /// The content itself
    value: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inlay hint options used during static registration.
pub const InlayHintOptions = struct {
    /// The server provides support to resolve additional
    /// information for an inlay hint item.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A full diagnostic report with a set of related documents.
pub const RelatedFullDocumentDiagnosticReport = struct {
    /// Diagnostics of related documents. This information is useful
    /// in programming languages where code in a file A can generate
    /// diagnostics in a file B which A depends on. An example of
    /// such a language is C/C++ where marco definitions in a file
    /// a.cpp and result in errors in a header file b.hpp.
    related_documents: ?Pairs(DocumentUri, RelatedFullDocumentDiagnosticReportRelatedDocuments) = null,
    /// A full document diagnostic report.
    kind: enum { full } = .full,
    /// An optional result id. If provided it will
    /// be sent on the next diagnostic request for the
    /// same document.
    result_id: ?[]const u8 = null,
    /// The actual items.
    items: []const Diagnostic,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const RelatedFullDocumentDiagnosticReportRelatedDocuments = union(enum) {
    full_document_diagnostic_report: FullDocumentDiagnosticReport,
    unchanged_document_diagnostic_report: UnchangedDocumentDiagnosticReport,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An unchanged diagnostic report with a set of related documents.
pub const RelatedUnchangedDocumentDiagnosticReport = struct {
    /// Diagnostics of related documents. This information is useful
    /// in programming languages where code in a file A can generate
    /// diagnostics in a file B which A depends on. An example of
    /// such a language is C/C++ where marco definitions in a file
    /// a.cpp and result in errors in a header file b.hpp.
    related_documents: ?Pairs(DocumentUri, RelatedUnchangedDocumentDiagnosticReportRelatedDocuments) = null,
    /// A document diagnostic report indicating
    /// no changes to the last result. A server can
    /// only return `unchanged` if result ids are
    /// provided.
    kind: enum { unchanged } = .unchanged,
    /// A result id which will be sent on the next
    /// diagnostic request for the same document.
    result_id: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const RelatedUnchangedDocumentDiagnosticReportRelatedDocuments = union(enum) {
    full_document_diagnostic_report: FullDocumentDiagnosticReport,
    unchanged_document_diagnostic_report: UnchangedDocumentDiagnosticReport,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A partial result for a document diagnostic report.
pub const DocumentDiagnosticReportPartialResult = struct {
    related_documents: Pairs(DocumentUri, DocumentDiagnosticReportPartialResultRelatedDocuments),

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DocumentDiagnosticReportPartialResultRelatedDocuments = union(enum) {
    full_document_diagnostic_report: FullDocumentDiagnosticReport,
    unchanged_document_diagnostic_report: UnchangedDocumentDiagnosticReport,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Diagnostic options.
pub const DiagnosticOptions = struct {
    /// An optional identifier under which the diagnostics are
    /// managed by the client.
    identifier: ?[]const u8 = null,
    /// Whether the language has inter file dependencies meaning that
    /// editing code in one file can result in a different diagnostic
    /// set in another file. Inter file dependencies are common for
    /// most programming languages and typically uncommon for linters.
    inter_file_dependencies: bool,
    /// The server provides support for workspace diagnostics as well.
    workspace_diagnostics: bool,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A previous result id in a workspace pull request.
pub const PreviousResultId = struct {
    /// The URI for which the client knowns a
    /// result id.
    uri: DocumentUri,
    /// The value of the previous result id.
    value: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook document.
pub const NotebookDocument = struct {
    /// The notebook document's uri.
    uri: Uri,
    /// The type of the notebook.
    notebook_type: []const u8,
    /// The version number of this document (it will increase after each
    /// change, including undo/redo).
    version: i32,
    /// Additional metadata stored with the notebook
    /// document.
    ///
    /// Note: should always be an object literal (e.g. LSPObject)
    metadata: ?LspObject = null,
    /// The cells of a notebook.
    cells: []const NotebookCell,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An item to transfer a text document from the client to the
/// server.
pub const TextDocumentItem = struct {
    /// The text document's uri.
    uri: DocumentUri,
    /// The text document's language identifier.
    language_id: LanguageKind,
    /// The version number of this document (it will increase after each
    /// change, including undo/redo).
    version: i32,
    /// The content of the opened text document.
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Options specific to a notebook plus its cells
/// to be synced to the server.
///
/// If a selector provides a notebook document
/// filter but no cell selector all cells of a
/// matching notebook document will be synced.
///
/// If a selector provides no notebook document
/// filter but only a cell selector all notebook
/// document that contain at least one matching
/// cell will be synced.
pub const NotebookDocumentSyncOptions = struct {
    /// The notebooks to be synced
    notebook_selector: []const NotebookDocumentSyncOptionsNotebookSelector,
    /// Whether save notification should be forwarded to
    /// the server. Will only be honored if mode === `notebook`.
    save: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookDocumentSyncOptionsNotebookSelector = union(enum) {
    notebook_document_filter_with_notebook: NotebookDocumentFilterWithNotebook,
    notebook_document_filter_with_cells: NotebookDocumentFilterWithCells,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A versioned notebook document identifier.
pub const VersionedNotebookDocumentIdentifier = struct {
    /// The version number of this notebook document.
    version: i32,
    /// The notebook document's uri.
    uri: Uri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A change event for a notebook document.
pub const NotebookDocumentChangeEvent = struct {
    /// The changed meta data if any.
    ///
    /// Note: should always be an object literal (e.g. LSPObject)
    metadata: ?LspObject = null,
    /// Changes to cells
    cells: ?NotebookDocumentCellChanges = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A literal to identify a notebook document in the client.
pub const NotebookDocumentIdentifier = struct {
    /// The notebook document's uri.
    uri: Uri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provides information about the context in which an inline completion was requested.
pub const InlineCompletionContext = struct {
    /// Describes how the inline completion was triggered.
    trigger_kind: InlineCompletionTriggerKind,
    /// Provides information about the currently selected item in the autocomplete widget if it is visible.
    selected_completion_info: ?SelectedCompletionInfo = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A string value used as a snippet is a template which allows to insert text
/// and to control the editor cursor when insertion happens.
///
/// A snippet can define tab stops and placeholders with `$1`, `$2`
/// and `${3:foo}`. `$0` defines the final tab stop, it defaults to
/// the end of the snippet. Variables are defined with `$name` and
/// `${name:default value}`.
pub const StringValue = struct {
    /// The kind of string value.
    kind: enum { snippet } = .snippet,
    /// The snippet string.
    value: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inline completion options used during static registration.
pub const InlineCompletionOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Text document content provider options.
pub const TextDocumentContentOptions = struct {
    /// The schemes for which the server provides content.
    schemes: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// General parameters to register for a notification or to register a provider.
pub const Registration = struct {
    /// The id used to register the request. The id can be used to deregister
    /// the request again.
    id: []const u8,
    /// The method / capability to register for.
    method: []const u8,
    /// Options necessary for the registration.
    register_options: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// General parameters to unregister a request or notification.
pub const Unregistration = struct {
    /// The id used to unregister the request or notification. Usually an id
    /// provided during the register request.
    id: []const u8,
    /// The method to unregister for.
    method: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceFoldersInitializeParams = struct {
    /// The workspace folders configured in the client when the server starts.
    ///
    /// This property is only available if the client supports workspace folders.
    /// It can be `null` if the client supports workspace folders but none are
    /// configured.
    workspace_folders: ??[]const WorkspaceFolder = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .workspace_folders = .{
            .codec = fields.LeftOutOrNull([]const WorkspaceFolder),
            .omit_if = fields.LeftOutOrNull([]const WorkspaceFolder).isLeftOut,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines the capabilities provided by a language
/// server.
pub const ServerCapabilities = struct {
    /// The position encoding the server picked from the encodings offered
    /// by the client via the client capability `general.positionEncodings`.
    ///
    /// If the client didn't provide any position encodings the only valid
    /// value that a server can return is 'utf-16'.
    ///
    /// If omitted it defaults to 'utf-16'.
    position_encoding: ?PositionEncodingKind = null,
    /// Defines how text documents are synced. Is either a detailed structure
    /// defining each notification or for backwards compatibility the
    /// TextDocumentSyncKind number.
    text_document_sync: ?ServerCapabilitiesTextDocumentSync = null,
    /// Defines how notebook documents are synced.
    notebook_document_sync: ?NotebookDocumentSyncRegistrationOptions = null,
    /// The server provides completion support.
    completion_provider: ?CompletionOptions = null,
    /// The server provides hover support.
    hover_provider: ?ServerCapabilitiesHoverProvider = null,
    /// The server provides signature help support.
    signature_help_provider: ?SignatureHelpOptions = null,
    /// The server provides Goto Declaration support.
    declaration_provider: ?ServerCapabilitiesDeclarationProvider = null,
    /// The server provides goto definition support.
    definition_provider: ?ServerCapabilitiesDefinitionProvider = null,
    /// The server provides Goto Type Definition support.
    type_definition_provider: ?ServerCapabilitiesTypeDefinitionProvider = null,
    /// The server provides Goto Implementation support.
    implementation_provider: ?ServerCapabilitiesImplementationProvider = null,
    /// The server provides find references support.
    references_provider: ?ServerCapabilitiesReferencesProvider = null,
    /// The server provides document highlight support.
    document_highlight_provider: ?ServerCapabilitiesDocumentHighlightProvider = null,
    /// The server provides document symbol support.
    document_symbol_provider: ?ServerCapabilitiesDocumentSymbolProvider = null,
    /// The server provides code actions. CodeActionOptions may only be
    /// specified if the client states that it supports
    /// `codeActionLiteralSupport` in its initial `initialize` request.
    code_action_provider: ?ServerCapabilitiesCodeActionProvider = null,
    /// The server provides code lens.
    code_lens_provider: ?CodeLensOptions = null,
    /// The server provides document link support.
    document_link_provider: ?DocumentLinkOptions = null,
    /// The server provides color provider support.
    color_provider: ?ServerCapabilitiesColorProvider = null,
    /// The server provides workspace symbol support.
    workspace_symbol_provider: ?ServerCapabilitiesWorkspaceSymbolProvider = null,
    /// The server provides document formatting.
    document_formatting_provider: ?ServerCapabilitiesDocumentFormattingProvider = null,
    /// The server provides document range formatting.
    document_range_formatting_provider: ?ServerCapabilitiesDocumentRangeFormattingProvider = null,
    /// The server provides document formatting on typing.
    document_on_type_formatting_provider: ?DocumentOnTypeFormattingOptions = null,
    /// The server provides rename support. RenameOptions may only be
    /// specified if the client states that it supports
    /// `prepareSupport` in its initial `initialize` request.
    rename_provider: ?ServerCapabilitiesRenameProvider = null,
    /// The server provides folding provider support.
    folding_range_provider: ?ServerCapabilitiesFoldingRangeProvider = null,
    /// The server provides selection range support.
    selection_range_provider: ?ServerCapabilitiesSelectionRangeProvider = null,
    /// The server provides execute command support.
    execute_command_provider: ?ExecuteCommandOptions = null,
    /// The server provides call hierarchy support.
    call_hierarchy_provider: ?ServerCapabilitiesCallHierarchyProvider = null,
    /// The server provides linked editing range support.
    linked_editing_range_provider: ?ServerCapabilitiesLinkedEditingRangeProvider = null,
    /// The server provides semantic tokens support.
    semantic_tokens_provider: ?ServerCapabilitiesSemanticTokensProvider = null,
    /// The server provides moniker support.
    moniker_provider: ?ServerCapabilitiesMonikerProvider = null,
    /// The server provides type hierarchy support.
    type_hierarchy_provider: ?ServerCapabilitiesTypeHierarchyProvider = null,
    /// The server provides inline values.
    inline_value_provider: ?ServerCapabilitiesInlineValueProvider = null,
    /// The server provides inlay hints.
    inlay_hint_provider: ?ServerCapabilitiesInlayHintProvider = null,
    /// The server has support for pull model diagnostics.
    diagnostic_provider: ?ServerCapabilitiesDiagnosticProvider = null,
    /// Inline completion options used during static registration.
    inline_completion_provider: ?ServerCapabilitiesInlineCompletionProvider = null,
    /// Workspace specific server capabilities.
    workspace: ?WorkspaceOptions = null,
    /// Experimental server capabilities.
    experimental: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesInlineCompletionProvider = union(enum) {
    boolean: bool,
    inline_completion_options: InlineCompletionOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDiagnosticProvider = union(enum) {
    diagnostic_registration_options: DiagnosticRegistrationOptions,
    diagnostic_options: DiagnosticOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        diagnostic_registration_options: DiagnosticRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        diagnostic_options: DiagnosticOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesInlayHintProvider = union(enum) {
    boolean: bool,
    inlay_hint_registration_options: InlayHintRegistrationOptions,
    inlay_hint_options: InlayHintOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        inlay_hint_registration_options: InlayHintRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        inlay_hint_options: InlayHintOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesInlineValueProvider = union(enum) {
    boolean: bool,
    inline_value_registration_options: InlineValueRegistrationOptions,
    inline_value_options: InlineValueOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        inline_value_registration_options: InlineValueRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        inline_value_options: InlineValueOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesTypeHierarchyProvider = union(enum) {
    boolean: bool,
    type_hierarchy_registration_options: TypeHierarchyRegistrationOptions,
    type_hierarchy_options: TypeHierarchyOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        type_hierarchy_registration_options: TypeHierarchyRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        type_hierarchy_options: TypeHierarchyOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesMonikerProvider = union(enum) {
    boolean: bool,
    moniker_registration_options: MonikerRegistrationOptions,
    moniker_options: MonikerOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        moniker_registration_options: MonikerRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        moniker_options: MonikerOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesSemanticTokensProvider = union(enum) {
    semantic_tokens_registration_options: SemanticTokensRegistrationOptions,
    semantic_tokens_options: SemanticTokensOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        semantic_tokens_registration_options: SemanticTokensRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        semantic_tokens_options: SemanticTokensOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesLinkedEditingRangeProvider = union(enum) {
    boolean: bool,
    linked_editing_range_registration_options: LinkedEditingRangeRegistrationOptions,
    linked_editing_range_options: LinkedEditingRangeOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        linked_editing_range_registration_options: LinkedEditingRangeRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        linked_editing_range_options: LinkedEditingRangeOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesCallHierarchyProvider = union(enum) {
    boolean: bool,
    call_hierarchy_registration_options: CallHierarchyRegistrationOptions,
    call_hierarchy_options: CallHierarchyOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        call_hierarchy_registration_options: CallHierarchyRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        call_hierarchy_options: CallHierarchyOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesSelectionRangeProvider = union(enum) {
    boolean: bool,
    selection_range_registration_options: SelectionRangeRegistrationOptions,
    selection_range_options: SelectionRangeOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        selection_range_registration_options: SelectionRangeRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        selection_range_options: SelectionRangeOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesFoldingRangeProvider = union(enum) {
    boolean: bool,
    folding_range_registration_options: FoldingRangeRegistrationOptions,
    folding_range_options: FoldingRangeOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        folding_range_registration_options: FoldingRangeRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        folding_range_options: FoldingRangeOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesRenameProvider = union(enum) {
    boolean: bool,
    rename_options: RenameOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDocumentRangeFormattingProvider = union(enum) {
    boolean: bool,
    document_range_formatting_options: DocumentRangeFormattingOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDocumentFormattingProvider = union(enum) {
    boolean: bool,
    document_formatting_options: DocumentFormattingOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesWorkspaceSymbolProvider = union(enum) {
    boolean: bool,
    workspace_symbol_options: WorkspaceSymbolOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesColorProvider = union(enum) {
    boolean: bool,
    document_color_registration_options: DocumentColorRegistrationOptions,
    document_color_options: DocumentColorOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        document_color_registration_options: DocumentColorRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        document_color_options: DocumentColorOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesCodeActionProvider = union(enum) {
    boolean: bool,
    code_action_options: CodeActionOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDocumentSymbolProvider = union(enum) {
    boolean: bool,
    document_symbol_options: DocumentSymbolOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDocumentHighlightProvider = union(enum) {
    boolean: bool,
    document_highlight_options: DocumentHighlightOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesReferencesProvider = union(enum) {
    boolean: bool,
    reference_options: ReferenceOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesImplementationProvider = union(enum) {
    boolean: bool,
    implementation_registration_options: ImplementationRegistrationOptions,
    implementation_options: ImplementationOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        implementation_registration_options: ImplementationRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        implementation_options: ImplementationOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesTypeDefinitionProvider = union(enum) {
    boolean: bool,
    type_definition_registration_options: TypeDefinitionRegistrationOptions,
    type_definition_options: TypeDefinitionOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        type_definition_registration_options: TypeDefinitionRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        type_definition_options: TypeDefinitionOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesDefinitionProvider = union(enum) {
    boolean: bool,
    definition_options: DefinitionOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesDeclarationProvider = union(enum) {
    boolean: bool,
    declaration_registration_options: DeclarationRegistrationOptions,
    declaration_options: DeclarationOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        boolean: bool,
        declaration_registration_options: DeclarationRegistrationOptions,
        not_document_selector: fields.HasOrNull("documentSelector"),
        declaration_options: DeclarationOptions,

        pub const strand = .{ .untagged = true };
    };
};

pub const ServerCapabilitiesHoverProvider = union(enum) {
    boolean: bool,
    hover_options: HoverOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCapabilitiesTextDocumentSync = union(enum) {
    text_document_sync_options: TextDocumentSyncOptions,
    text_document_sync_kind: TextDocumentSyncKind,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Information about the server
pub const ServerInfo = struct {
    /// The name of the server as defined by the server.
    name: []const u8,
    /// The server's version as defined by the server.
    version: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A text document identifier to denote a specific version of a text document.
pub const VersionedTextDocumentIdentifier = struct {
    /// The version number of this document.
    version: i32,
    /// The text document's uri.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Save options.
pub const SaveOptions = struct {
    /// The client is supposed to include the content on save.
    include_text: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An event describing a file change.
pub const FileEvent = struct {
    /// The file's uri.
    uri: DocumentUri,
    /// The change type.
    type: FileChangeType,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const FileSystemWatcher = struct {
    /// The glob pattern to watch. See glob pattern for more detail.
    glob_pattern: GlobPattern,
    /// The kind of events of interest. If omitted it defaults
    /// to WatchKind.Create | WatchKind.Change | WatchKind.Delete
    /// which is 7.
    kind: ?WatchKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a diagnostic, such as a compiler error or warning. Diagnostic objects
/// are only valid in the scope of a resource.
pub const Diagnostic = struct {
    /// The range at which the message applies
    range: Range,
    /// The diagnostic's severity. To avoid interpretation mismatches when a
    /// server is used with different clients it is highly recommended that servers
    /// always provide a severity value.
    severity: ?DiagnosticSeverity = null,
    /// The diagnostic's code, which usually appear in the user interface.
    code: ?DiagnosticCode = null,
    /// An optional property to describe the error code.
    /// Requires the code field (above) to be present/not null.
    code_description: ?CodeDescription = null,
    /// A human-readable string describing the source of this
    /// diagnostic, e.g. 'typescript' or 'super lint'. It usually
    /// appears in the user interface.
    source: ?[]const u8 = null,
    /// The diagnostic's message. It usually appears in the user interface.
    ///
    /// capability `textDocument.diagnostic.markupMessageSupport`.
    message: DiagnosticMessage,
    /// Additional metadata about the diagnostic.
    tags: ?[]const DiagnosticTag = null,
    /// An array of related diagnostic information, e.g. when symbol-names within
    /// a scope collide all definitions can be marked via this property.
    related_information: ?[]const DiagnosticRelatedInformation = null,
    /// A data entry field that is preserved between a `textDocument/publishDiagnostics`
    /// notification and `textDocument/codeAction` request.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DiagnosticMessage = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DiagnosticCode = union(enum) {
    integer: i32,
    string: []const u8,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Contains additional information about the context in which a completion request is triggered.
pub const CompletionContext = struct {
    /// How the completion was triggered.
    trigger_kind: CompletionTriggerKind,
    /// The trigger character (a single character) that has trigger code complete.
    /// Is undefined if `triggerKind !== CompletionTriggerKind.TriggerCharacter`
    trigger_character: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Additional details for a completion item label.
pub const CompletionItemLabelDetails = struct {
    /// An optional string which is rendered less prominently directly after label,
    /// without any spacing. Should be used for function signatures and type annotations.
    detail: ?[]const u8 = null,
    /// An optional string which is rendered less prominently after CompletionItem.detail. Should be used
    /// for fully qualified names and file paths.
    description: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A special text edit to provide an insert and a replace operation.
pub const InsertReplaceEdit = struct {
    /// The string to be inserted.
    new_text: []const u8,
    /// The range if the insert is requested
    insert: Range,
    /// The range if the replace is requested.
    replace: Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// In many cases the items of an actual completion result share the same
/// value for properties like `commitCharacters` or the range of a text
/// edit. A completion list can therefore define item defaults which will
/// be used if a completion item itself doesn't specify the value.
///
/// If a completion list specifies a default value and a completion item
/// also specifies a corresponding value, the rules for combining these are
/// defined by `applyKinds` (if the client supports it), defaulting to
/// ApplyKind.Replace.
///
/// Servers are only allowed to return default values if the client
/// signals support for this via the `completionList.itemDefaults`
/// capability.
pub const CompletionItemDefaults = struct {
    /// A default commit character set.
    commit_characters: ?[]const []const u8 = null,
    /// A default edit range.
    edit_range: ?CompletionItemDefaultsEditRange = null,
    /// A default insert text format.
    insert_text_format: ?InsertTextFormat = null,
    /// A default insert text mode.
    insert_text_mode: ?InsertTextMode = null,
    /// A default data value.
    data: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CompletionItemDefaultsEditRange = union(enum) {
    range: Range,
    edit_range_with_insert_replace: EditRangeWithInsertReplace,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Specifies how fields from a completion item should be combined with those
/// from `completionList.itemDefaults`.
///
/// If unspecified, all fields will be treated as ApplyKind.Replace.
///
/// If a field's value is ApplyKind.Replace, the value from a completion item (if
/// provided and not `null`) will always be used instead of the value from
/// `completionItem.itemDefaults`.
///
/// If a field's value is ApplyKind.Merge, the values will be merged using the rules
/// defined against each field below.
///
/// Servers are only allowed to return `applyKind` if the client
/// signals support for this via the `completionList.applyKindSupport`
/// capability.
pub const CompletionItemApplyKinds = struct {
    /// Specifies whether commitCharacters on a completion will replace or be
    /// merged with those in `completionList.itemDefaults.commitCharacters`.
    ///
    /// If ApplyKind.Replace, the commit characters from the completion item will
    /// always be used unless not provided, in which case those from
    /// `completionList.itemDefaults.commitCharacters` will be used. An
    /// empty list can be used if a completion item does not have any commit
    /// characters and also should not use those from
    /// `completionList.itemDefaults.commitCharacters`.
    ///
    /// If ApplyKind.Merge the commitCharacters for the completion will be the
    /// union of all values in both `completionList.itemDefaults.commitCharacters`
    /// and the completion's own `commitCharacters`.
    commit_characters: ?ApplyKind = null,
    /// Specifies whether the `data` field on a completion will replace or
    /// be merged with data from `completionList.itemDefaults.data`.
    ///
    /// If ApplyKind.Replace, the data from the completion item will be used if
    /// provided (and not `null`), otherwise
    /// `completionList.itemDefaults.data` will be used. An empty object can
    /// be used if a completion item does not have any data but also should
    /// not use the value from `completionList.itemDefaults.data`.
    ///
    /// If ApplyKind.Merge, a shallow merge will be performed between
    /// `completionList.itemDefaults.data` and the completion's own data
    /// using the following rules:
    ///
    /// - If a completion's `data` field is not provided (or `null`), the
    ///   entire `data` field from `completionList.itemDefaults.data` will be
    ///   used as-is.
    /// - If a completion's `data` field is provided, each field will
    ///   overwrite the field of the same name in
    ///   `completionList.itemDefaults.data` but no merging of nested fields
    ///   within that value will occur.
    data: ?ApplyKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Completion options.
pub const CompletionOptions = struct {
    /// Most tools trigger completion request automatically without explicitly requesting
    /// it using a keyboard shortcut (e.g. Ctrl+Space). Typically they do so when the user
    /// starts to type an identifier. For example if the user types `c` in a JavaScript file
    /// code complete will automatically pop up present `console` besides others as a
    /// completion item. Characters that make up identifiers don't need to be listed here.
    ///
    /// If code complete should automatically be trigger on characters not being valid inside
    /// an identifier (for example `.` in JavaScript) list them in `triggerCharacters`.
    trigger_characters: ?[]const []const u8 = null,
    /// The list of all possible characters that commit a completion. This field can be used
    /// if clients don't support individual commit characters per completion item. See
    /// `ClientCapabilities.textDocument.completion.completionItem.commitCharactersSupport`
    ///
    /// If a server provides both `allCommitCharacters` and commit characters on an individual
    /// completion item the ones on the completion item win.
    all_commit_characters: ?[]const []const u8 = null,
    /// The server provides support to resolve additional
    /// information for a completion item.
    resolve_provider: ?bool = null,
    /// The server supports the following `CompletionItem` specific
    /// capabilities.
    completion_item: ?ServerCompletionItemOptions = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Hover options.
pub const HoverOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Additional information about the context in which a signature help request was triggered.
pub const SignatureHelpContext = struct {
    /// Action that caused signature help to be triggered.
    trigger_kind: SignatureHelpTriggerKind,
    /// Character that caused signature help to be triggered.
    ///
    /// This is undefined when `triggerKind !== SignatureHelpTriggerKind.TriggerCharacter`
    trigger_character: ?[]const u8 = null,
    /// `true` if signature help was already showing when it was triggered.
    ///
    /// Retriggers occurs when the signature help is already active and can be caused by actions such as
    /// typing a trigger character, a cursor move, or document content changes.
    is_retrigger: bool,
    /// The currently active `SignatureHelp`.
    ///
    /// The `activeSignatureHelp` has its `SignatureHelp.activeSignature` field updated based on
    /// the user navigating through available signatures.
    active_signature_help: ?SignatureHelp = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents the signature of something callable. A signature
/// can have a label, like a function-name, a doc-comment, and
/// a set of parameters.
pub const SignatureInformation = struct {
    /// The label of this signature. Will be shown in
    /// the UI.
    label: []const u8,
    /// The human-readable doc-comment of this signature. Will be shown
    /// in the UI but can be omitted.
    documentation: ?SignatureInformationDocumentation = null,
    /// The parameters of this signature.
    parameters: ?[]const ParameterInformation = null,
    /// The index of the active parameter.
    ///
    /// If `null`, no parameter of the signature is active (for example a named
    /// argument that does not match any declared parameters). This is only valid
    /// if the client specifies the client capability
    /// `textDocument.signatureHelp.noActiveParameterSupport === true`
    ///
    /// If provided (or `null`), this is used in place of
    /// `SignatureHelp.activeParameter`.
    active_parameter: ??u32 = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .active_parameter = .{
            .codec = fields.LeftOutOrNull(u32),
            .omit_if = fields.LeftOutOrNull(u32).isLeftOut,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SignatureInformationDocumentation = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Server Capabilities for a SignatureHelpRequest.
pub const SignatureHelpOptions = struct {
    /// List of characters that trigger signature help automatically.
    trigger_characters: ?[]const []const u8 = null,
    /// List of characters that re-trigger signature help.
    ///
    /// These trigger characters are only active when signature help is already showing. All trigger characters
    /// are also counted as re-trigger characters.
    retrigger_characters: ?[]const []const u8 = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Server Capabilities for a DefinitionRequest.
pub const DefinitionOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Value-object that contains additional information when
/// requesting references.
pub const ReferenceContext = struct {
    /// Include the declaration of the current symbol.
    include_declaration: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Reference options.
pub const ReferenceOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentHighlightRequest.
pub const DocumentHighlightOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A base for all symbol information.
pub const BaseSymbolInformation = struct {
    /// The name of this symbol.
    name: []const u8,
    /// The kind of this symbol.
    kind: SymbolKind,
    /// Tags for this symbol.
    tags: ?[]const SymbolTag = null,
    /// The name of the symbol containing this symbol. This information is for
    /// user interface purposes (e.g. to render a qualifier in the user interface
    /// if necessary). It can't be used to re-infer a hierarchy for the document
    /// symbols.
    container_name: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentSymbolRequest.
pub const DocumentSymbolOptions = struct {
    /// A human-readable string that is shown when multiple outlines trees
    /// are shown for the same document.
    label: ?[]const u8 = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Contains additional diagnostic information about the context in which
/// a code action is run.
pub const CodeActionContext = struct {
    /// An array of diagnostics known on the client side overlapping the range provided to the
    /// `textDocument/codeAction` request. They are provided so that the server knows which
    /// errors are currently presented to the user for the given range. There is no guarantee
    /// that these accurately reflect the error state of the resource. The primary parameter
    /// to compute code actions is the provided range.
    diagnostics: []const Diagnostic,
    /// Requested kind of actions to return.
    ///
    /// Actions not of this kind are filtered out by the client before being shown. So servers
    /// can omit computing them.
    only: ?[]const CodeActionKind = null,
    /// The reason why code actions were requested.
    trigger_kind: ?CodeActionTriggerKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Captures why the code action is currently disabled.
pub const CodeActionDisabled = struct {
    /// Human readable description of why the code action is currently disabled.
    ///
    /// This is displayed in the code actions UI.
    reason: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a CodeActionRequest.
pub const CodeActionOptions = struct {
    /// CodeActionKinds that this server may return.
    ///
    /// The list of kinds may be generic, such as `CodeActionKind.Refactor`, or the server
    /// may list out every specific kind they provide.
    code_action_kinds: ?[]const CodeActionKind = null,
    /// Static documentation for a class of code actions.
    ///
    /// Documentation from the provider should be shown in the code actions menu if either:
    ///
    /// - Code actions of `kind` are requested by the editor. In this case, the editor will show the documentation that
    ///   most closely matches the requested code action kind. For example, if a provider has documentation for
    ///   both `Refactor` and `RefactorExtract`, when the user requests code actions for `RefactorExtract`,
    ///   the editor will use the documentation for `RefactorExtract` instead of the documentation for `Refactor`.
    ///
    /// - Any code actions of `kind` are returned by the provider.
    ///
    /// At most one documentation entry should be shown per provider.
    documentation: ?[]const CodeActionKindDocumentation = null,
    /// The server provides support to resolve additional
    /// information for a code action.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Location with only uri and does not include range.
pub const LocationUriOnly = struct {
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Server capabilities for a WorkspaceSymbolRequest.
pub const WorkspaceSymbolOptions = struct {
    /// The server provides support to resolve additional
    /// information for a workspace symbol.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Code Lens provider options of a CodeLensRequest.
pub const CodeLensOptions = struct {
    /// Code lens has a resolve provider as well.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentLinkRequest.
pub const DocumentLinkOptions = struct {
    /// Document links have a resolve provider as well.
    resolve_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Value-object describing what options formatting should use.
pub const FormattingOptions = struct {
    /// Size of a tab in spaces.
    tab_size: u32,
    /// Prefer spaces over tabs.
    insert_spaces: bool,
    /// Trim trailing whitespace on a line.
    trim_trailing_whitespace: ?bool = null,
    /// Insert a newline character at the end of the file if one does not exist.
    insert_final_newline: ?bool = null,
    /// Trim all newlines after the final newline at the end of the file.
    trim_final_newlines: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentFormattingRequest.
pub const DocumentFormattingOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentRangeFormattingRequest.
pub const DocumentRangeFormattingOptions = struct {
    /// Whether the server supports formatting multiple ranges at once.
    ranges_support: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a DocumentOnTypeFormattingRequest.
pub const DocumentOnTypeFormattingOptions = struct {
    /// A character on which formatting should be triggered, like `{`.
    first_trigger_character: []const u8,
    /// More trigger characters.
    more_trigger_character: ?[]const []const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Provider options for a RenameRequest.
pub const RenameOptions = struct {
    /// Renames should be checked and tested before being executed.
    prepare_provider: ?bool = null,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const PrepareRenamePlaceholder = struct {
    range: Range,
    placeholder: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const PrepareRenameDefaultBehavior = struct {
    default_behavior: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The server capabilities of a ExecuteCommandRequest.
pub const ExecuteCommandOptions = struct {
    /// The commands to be executed on the server
    commands: []const []const u8,
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Additional data about a workspace edit.
pub const WorkspaceEditMetadata = struct {
    /// Signal to the editor that this edit is a refactoring.
    is_refactoring: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkDoneProgressOptions = struct {
    work_done_progress: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensLegend = struct {
    /// The token types a server uses.
    token_types: []const []const u8,
    /// The token modifiers a server uses.
    token_modifiers: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Semantic tokens options to support deltas for full documents
pub const SemanticTokensFullDelta = struct {
    /// The server supports deltas for full documents.
    delta: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A text document identifier to optionally denote a specific version of a text document.
pub const OptionalVersionedTextDocumentIdentifier = struct {
    /// The version number of this document. If a versioned text document identifier
    /// is sent from the server to the client and the file is not open in the editor
    /// (the server has not received an open notification before) the server can send
    /// `null` to indicate that the version is unknown and the content on disk is the
    /// truth (as specified with document content ownership).
    version: ?i32,
    /// The text document's uri.
    uri: DocumentUri,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .version = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A special text edit with an additional change annotation.
pub const AnnotatedTextEdit = struct {
    /// The actual identifier of the change annotation
    annotation_id: ChangeAnnotationIdentifier,
    /// The range of the text document to be manipulated. To insert
    /// text into a document create a range where start === end.
    range: Range,
    /// The string to be inserted. For delete operations use an
    /// empty string.
    new_text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An interactive text edit.
pub const SnippetTextEdit = struct {
    /// The range of the text document to be manipulated.
    range: Range,
    /// The snippet to be inserted.
    snippet: StringValue,
    /// The actual identifier of the snippet edit.
    annotation_id: ?ChangeAnnotationIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A generic resource operation.
pub const ResourceOperation = struct {
    /// The resource operation kind.
    kind: []const u8,
    /// An optional annotation identifier describing the operation.
    annotation_id: ?ChangeAnnotationIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Options to create a file.
pub const CreateFileOptions = struct {
    /// Overwrite existing file. Overwrite wins over `ignoreIfExists`
    overwrite: ?bool = null,
    /// Ignore if exists.
    ignore_if_exists: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Rename file options
pub const RenameFileOptions = struct {
    /// Overwrite target if existing. Overwrite wins over `ignoreIfExists`
    overwrite: ?bool = null,
    /// Ignores if target exists.
    ignore_if_exists: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Delete file options
pub const DeleteFileOptions = struct {
    /// Delete the content recursively if a folder is denoted.
    recursive: ?bool = null,
    /// Ignore the operation if the file doesn't exist.
    ignore_if_not_exists: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A pattern to describe in which file operation requests or notifications
/// the server is interested in receiving.
pub const FileOperationPattern = struct {
    /// The glob pattern to match. Glob patterns can have the following syntax:
    /// - `*` to match zero or more characters in a path segment
    /// - `?` to match on one character in a path segment
    /// - `**` to match any number of path segments, including none
    /// - `{}` to group sub patterns into an OR expression. (e.g. `**​/*.{ts,js}` matches all TypeScript and JavaScript files)
    /// - `[]` to declare a range of characters to match in a path segment (e.g., `example.[0-9]` to match on `example.0`, `example.1`, …)
    /// - `[!...]` to negate a range of characters to match in a path segment (e.g., `example.[!0-9]` to match on `example.a`, `example.b`, but not `example.0`)
    glob: []const u8,
    /// Whether to match files or folders with this pattern.
    ///
    /// Matches both if undefined.
    matches: ?FileOperationPatternKind = null,
    /// Additional options used during matching.
    options: ?FileOperationPatternOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A diagnostic report with a full set of problems.
pub const FullDocumentDiagnosticReport = struct {
    /// A full document diagnostic report.
    kind: enum { full } = .full,
    /// An optional result id. If provided it will
    /// be sent on the next diagnostic request for the
    /// same document.
    result_id: ?[]const u8 = null,
    /// The actual items.
    items: []const Diagnostic,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A diagnostic report indicating that the last returned
/// report is still accurate.
pub const UnchangedDocumentDiagnosticReport = struct {
    /// A document diagnostic report indicating
    /// no changes to the last result. A server can
    /// only return `unchanged` if result ids are
    /// provided.
    kind: enum { unchanged } = .unchanged,
    /// A result id which will be sent on the next
    /// diagnostic request for the same document.
    result_id: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A full document diagnostic report for a workspace diagnostic result.
pub const WorkspaceFullDocumentDiagnosticReport = struct {
    /// The URI for which diagnostic information is reported.
    uri: DocumentUri,
    /// The version number for which the diagnostics are reported.
    /// If the document is not marked as open `null` can be provided.
    version: ?i32,
    /// A full document diagnostic report.
    kind: enum { full } = .full,
    /// An optional result id. If provided it will
    /// be sent on the next diagnostic request for the
    /// same document.
    result_id: ?[]const u8 = null,
    /// The actual items.
    items: []const Diagnostic,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .version = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An unchanged document diagnostic report for a workspace diagnostic result.
pub const WorkspaceUnchangedDocumentDiagnosticReport = struct {
    /// The URI for which diagnostic information is reported.
    uri: DocumentUri,
    /// The version number for which the diagnostics are reported.
    /// If the document is not marked as open `null` can be provided.
    version: ?i32,
    /// A document diagnostic report indicating
    /// no changes to the last result. A server can
    /// only return `unchanged` if result ids are
    /// provided.
    kind: enum { unchanged } = .unchanged,
    /// A result id which will be sent on the next
    /// diagnostic request for the same document.
    result_id: []const u8,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .version = .{
            .codec = fields.OrNull,
        },
    } };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook cell.
///
/// A cell's document URI must be unique across ALL notebook
/// cells and can therefore be used to uniquely identify a
/// notebook cell or the cell's text document.
pub const NotebookCell = struct {
    /// The cell's kind
    kind: NotebookCellKind,
    /// The URI of the cell's text document
    /// content.
    document: DocumentUri,
    /// Additional metadata stored with the cell.
    ///
    /// Note: should always be an object literal (e.g. LSPObject)
    metadata: ?LspObject = null,
    /// Additional execution summary information
    /// if supported by the client.
    execution_summary: ?ExecutionSummary = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookDocumentFilterWithNotebook = struct {
    /// The notebook to be synced If a string
    /// value is provided it matches against the
    /// notebook type. '*' matches every notebook.
    notebook: NotebookDocumentFilterWithNotebookNotebook,
    /// The cells of the matching notebook to be synced.
    cells: ?[]const NotebookCellLanguage = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookDocumentFilterWithNotebookNotebook = union(enum) {
    string: []const u8,
    notebook_document_filter: NotebookDocumentFilter,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookDocumentFilterWithCells = struct {
    /// The notebook to be synced If a string
    /// value is provided it matches against the
    /// notebook type. '*' matches every notebook.
    notebook: ?NotebookDocumentFilterWithCellsNotebook = null,
    /// The cells of the matching notebook to be synced.
    cells: []const NotebookCellLanguage,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookDocumentFilterWithCellsNotebook = union(enum) {
    string: []const u8,
    notebook_document_filter: NotebookDocumentFilter,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Cell changes to a notebook document.
pub const NotebookDocumentCellChanges = struct {
    /// Changes to the cell structure to add or
    /// remove cells.
    structure: ?NotebookDocumentCellChangeStructure = null,
    /// Changes to notebook cells properties like its
    /// kind, execution summary or metadata.
    data: ?[]const NotebookCell = null,
    /// Changes to the text content of notebook cells.
    text_content: ?[]const NotebookDocumentCellContentChanges = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describes the currently selected completion item.
pub const SelectedCompletionInfo = struct {
    /// The range that will be replaced if this completion item is accepted.
    range: Range,
    /// The text the range will be replaced with if this completion is accepted.
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Information about the client
pub const ClientInfo = struct {
    /// The name of the client as defined by the client.
    name: []const u8,
    /// The client's version as defined by the client.
    version: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines the capabilities provided by the client.
pub const ClientCapabilities = struct {
    /// Workspace specific client capabilities.
    workspace: ?WorkspaceClientCapabilities = null,
    /// Text document specific client capabilities.
    text_document: ?TextDocumentClientCapabilities = null,
    /// Capabilities specific to the notebook document support.
    notebook_document: ?NotebookDocumentClientCapabilities = null,
    /// Window specific client capabilities.
    window: ?WindowClientCapabilities = null,
    /// General client capabilities.
    general: ?GeneralClientCapabilities = null,
    /// Experimental client capabilities.
    experimental: ?LspAny = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentSyncOptions = struct {
    /// Open and close notifications are sent to the server. If omitted open close notification should not
    /// be sent.
    open_close: ?bool = null,
    /// Change notifications are sent to the server. See TextDocumentSyncKind.None, TextDocumentSyncKind.Full
    /// and TextDocumentSyncKind.Incremental. If omitted it defaults to TextDocumentSyncKind.None.
    change: ?TextDocumentSyncKind = null,
    /// If present will save notifications are sent to the server. If omitted the notification should not be
    /// sent.
    will_save: ?bool = null,
    /// If present will save wait until requests are sent to the server. If omitted the request should not be
    /// sent.
    will_save_wait_until: ?bool = null,
    /// If present save notifications are sent to the server. If omitted the notification should not be
    /// sent.
    save: ?TextDocumentSyncOptionsSave = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentSyncOptionsSave = union(enum) {
    boolean: bool,
    save_options: SaveOptions,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines workspace specific capabilities of the server.
pub const WorkspaceOptions = struct {
    /// The server supports workspace folder.
    workspace_folders: ?WorkspaceFoldersServerCapabilities = null,
    /// The server is interested in notifications/requests for operations on files.
    file_operations: ?FileOperationOptions = null,
    /// The server supports the `workspace/textDocumentContent` request.
    text_document_content: ?TextDocumentContentRegistrationOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentContentChangePartial = struct {
    /// The range of the document that changed.
    range: Range,
    /// The optional length of the range that got replaced.
    ///
    /// The protocol has deprecated it: use range instead.
    range_length: ?u32 = null,
    /// The new text for the provided range.
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentContentChangeWholeDocument = struct {
    /// The new text of the whole document.
    text: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Structure to capture a description for an error code.
pub const CodeDescription = struct {
    /// An URI to open with more information about the diagnostic error.
    href: Uri,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a related message and source code location for a diagnostic. This should be
/// used to point to code locations that cause or related to a diagnostics, e.g when duplicating
/// a symbol in a scope.
pub const DiagnosticRelatedInformation = struct {
    /// The location of this related diagnostic information.
    location: Location,
    /// The message of this related diagnostic information.
    message: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Edit range variant that includes ranges for insert and replace operations.
pub const EditRangeWithInsertReplace = struct {
    insert: Range,
    replace: Range,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ServerCompletionItemOptions = struct {
    /// The server has support for completion item label
    /// details (see also `CompletionItemLabelDetails`) when
    /// receiving a completion item in a resolve call.
    label_details_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The protocol has deprecated it: use MarkupContent instead.
pub const MarkedStringWithLanguage = struct {
    language: []const u8,
    value: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents a parameter of a callable-signature. A parameter can
/// have a label and a doc-comment.
pub const ParameterInformation = struct {
    /// The label of this parameter information.
    ///
    /// Either a string or an inclusive start and exclusive end offsets within its containing
    /// signature label. (see SignatureInformation.label). The offsets are based on a UTF-16
    /// string representation as `Position` and `Range` does.
    ///
    /// To avoid ambiguities a server should use the [start, end] offset value instead of using
    /// a substring. Whether a client support this is controlled via `labelOffsetSupport` client
    /// capability.
    ///
    /// *Note*: a label of type string should be a substring of its containing signature label.
    /// Its intended use case is to highlight the parameter label part in the `SignatureInformation.label`.
    label: ParameterInformationLabel,
    /// The human-readable doc-comment of this parameter. Will be shown
    /// in the UI but can be omitted.
    documentation: ?ParameterInformationDocumentation = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ParameterInformationDocumentation = union(enum) {
    string: []const u8,
    markup_content: MarkupContent,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ParameterInformationLabel = union(enum) {
    string: []const u8,
    tuple: [2]u32,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Documentation for a class of code actions.
pub const CodeActionKindDocumentation = struct {
    /// The kind of the code action being documented.
    ///
    /// If the kind is generic, such as `CodeActionKind.Refactor`, the documentation will be shown whenever any
    /// refactorings are returned. If the kind if more specific, such as `CodeActionKind.RefactorExtract`, the
    /// documentation will only be shown when extract refactoring code actions are returned.
    kind: CodeActionKind,
    /// Command that is ued to display the documentation to the user.
    ///
    /// The title of this documentation code action is taken from {@linkcode Command.title}
    command: Command,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Matching options for the file operation pattern.
pub const FileOperationPatternOptions = struct {
    /// The pattern should be matched ignoring casing.
    ignore_case: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ExecutionSummary = struct {
    /// A strict monotonically increasing value
    /// indicating the execution order of a cell
    /// inside a notebook.
    execution_order: u32,
    /// Whether the execution was successful or
    /// not if known by the client.
    success: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookCellLanguage = struct {
    language: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Structural changes to cells in a notebook document.
pub const NotebookDocumentCellChangeStructure = struct {
    /// The change to the cell array.
    array: NotebookCellArrayChange,
    /// Additional opened cell text documents.
    did_open: ?[]const TextDocumentItem = null,
    /// Additional closed cell text documents.
    did_close: ?[]const TextDocumentIdentifier = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Content changes to a cell in a notebook document.
pub const NotebookDocumentCellContentChanges = struct {
    document: VersionedTextDocumentIdentifier,
    changes: []const TextDocumentContentChangeEvent,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Workspace specific client capabilities.
pub const WorkspaceClientCapabilities = struct {
    /// The client supports applying batch edits
    /// to the workspace by supporting the request
    /// 'workspace/applyEdit'
    apply_edit: ?bool = null,
    /// Capabilities specific to `WorkspaceEdit`s.
    workspace_edit: ?WorkspaceEditClientCapabilities = null,
    /// Capabilities specific to the `workspace/didChangeConfiguration` notification.
    did_change_configuration: ?DidChangeConfigurationClientCapabilities = null,
    /// Capabilities specific to the `workspace/didChangeWatchedFiles` notification.
    did_change_watched_files: ?DidChangeWatchedFilesClientCapabilities = null,
    /// Capabilities specific to the `workspace/symbol` request.
    symbol: ?WorkspaceSymbolClientCapabilities = null,
    /// Capabilities specific to the `workspace/executeCommand` request.
    execute_command: ?ExecuteCommandClientCapabilities = null,
    /// The client has support for workspace folders.
    workspace_folders: ?bool = null,
    /// The client supports `workspace/configuration` requests.
    configuration: ?bool = null,
    /// Capabilities specific to the semantic token requests scoped to the
    /// workspace.
    semantic_tokens: ?SemanticTokensWorkspaceClientCapabilities = null,
    /// Capabilities specific to the code lens requests scoped to the
    /// workspace.
    code_lens: ?CodeLensWorkspaceClientCapabilities = null,
    /// The client has support for file notifications/requests for user operations on files.
    ///
    /// Since 3.16.0
    file_operations: ?FileOperationClientCapabilities = null,
    /// Capabilities specific to the inline values requests scoped to the
    /// workspace.
    inline_value: ?InlineValueWorkspaceClientCapabilities = null,
    /// Capabilities specific to the inlay hint requests scoped to the
    /// workspace.
    inlay_hint: ?InlayHintWorkspaceClientCapabilities = null,
    /// Capabilities specific to the diagnostic requests scoped to the
    /// workspace.
    diagnostics: ?DiagnosticWorkspaceClientCapabilities = null,
    /// Capabilities specific to the folding range requests scoped to the workspace.
    folding_range: ?FoldingRangeWorkspaceClientCapabilities = null,
    /// Capabilities specific to the `workspace/textDocumentContent` request.
    text_document_content: ?TextDocumentContentClientCapabilities = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Text document specific client capabilities.
pub const TextDocumentClientCapabilities = struct {
    /// Defines which synchronization capabilities the client supports.
    synchronization: ?TextDocumentSyncClientCapabilities = null,
    /// Defines which filters the client supports.
    filters: ?TextDocumentFilterClientCapabilities = null,
    /// Capabilities specific to the `textDocument/completion` request.
    completion: ?CompletionClientCapabilities = null,
    /// Capabilities specific to the `textDocument/hover` request.
    hover: ?HoverClientCapabilities = null,
    /// Capabilities specific to the `textDocument/signatureHelp` request.
    signature_help: ?SignatureHelpClientCapabilities = null,
    /// Capabilities specific to the `textDocument/declaration` request.
    declaration: ?DeclarationClientCapabilities = null,
    /// Capabilities specific to the `textDocument/definition` request.
    definition: ?DefinitionClientCapabilities = null,
    /// Capabilities specific to the `textDocument/typeDefinition` request.
    type_definition: ?TypeDefinitionClientCapabilities = null,
    /// Capabilities specific to the `textDocument/implementation` request.
    implementation: ?ImplementationClientCapabilities = null,
    /// Capabilities specific to the `textDocument/references` request.
    references: ?ReferenceClientCapabilities = null,
    /// Capabilities specific to the `textDocument/documentHighlight` request.
    document_highlight: ?DocumentHighlightClientCapabilities = null,
    /// Capabilities specific to the `textDocument/documentSymbol` request.
    document_symbol: ?DocumentSymbolClientCapabilities = null,
    /// Capabilities specific to the `textDocument/codeAction` request.
    code_action: ?CodeActionClientCapabilities = null,
    /// Capabilities specific to the `textDocument/codeLens` request.
    code_lens: ?CodeLensClientCapabilities = null,
    /// Capabilities specific to the `textDocument/documentLink` request.
    document_link: ?DocumentLinkClientCapabilities = null,
    /// Capabilities specific to the `textDocument/documentColor` and the
    /// `textDocument/colorPresentation` request.
    color_provider: ?DocumentColorClientCapabilities = null,
    /// Capabilities specific to the `textDocument/formatting` request.
    formatting: ?DocumentFormattingClientCapabilities = null,
    /// Capabilities specific to the `textDocument/rangeFormatting` request.
    range_formatting: ?DocumentRangeFormattingClientCapabilities = null,
    /// Capabilities specific to the `textDocument/onTypeFormatting` request.
    on_type_formatting: ?DocumentOnTypeFormattingClientCapabilities = null,
    /// Capabilities specific to the `textDocument/rename` request.
    rename: ?RenameClientCapabilities = null,
    /// Capabilities specific to the `textDocument/foldingRange` request.
    folding_range: ?FoldingRangeClientCapabilities = null,
    /// Capabilities specific to the `textDocument/selectionRange` request.
    selection_range: ?SelectionRangeClientCapabilities = null,
    /// Capabilities specific to the `textDocument/publishDiagnostics` notification.
    publish_diagnostics: ?PublishDiagnosticsClientCapabilities = null,
    /// Capabilities specific to the various call hierarchy requests.
    call_hierarchy: ?CallHierarchyClientCapabilities = null,
    /// Capabilities specific to the various semantic token request.
    semantic_tokens: ?SemanticTokensClientCapabilities = null,
    /// Capabilities specific to the `textDocument/linkedEditingRange` request.
    linked_editing_range: ?LinkedEditingRangeClientCapabilities = null,
    /// Client capabilities specific to the `textDocument/moniker` request.
    moniker: ?MonikerClientCapabilities = null,
    /// Capabilities specific to the various type hierarchy requests.
    type_hierarchy: ?TypeHierarchyClientCapabilities = null,
    /// Capabilities specific to the `textDocument/inlineValue` request.
    inline_value: ?InlineValueClientCapabilities = null,
    /// Capabilities specific to the `textDocument/inlayHint` request.
    inlay_hint: ?InlayHintClientCapabilities = null,
    /// Capabilities specific to the diagnostic pull model.
    diagnostic: ?DiagnosticClientCapabilities = null,
    /// Client capabilities specific to inline completions.
    inline_completion: ?InlineCompletionClientCapabilities = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Capabilities specific to the notebook document support.
pub const NotebookDocumentClientCapabilities = struct {
    /// Capabilities specific to notebook document synchronization
    synchronization: NotebookDocumentSyncClientCapabilities,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WindowClientCapabilities = struct {
    /// It indicates whether the client supports server initiated
    /// progress using the `window/workDoneProgress/create` request.
    ///
    /// The capability also controls Whether client supports handling
    /// of progress notifications. If set servers are allowed to report a
    /// `workDoneProgress` property in the request specific server
    /// capabilities.
    work_done_progress: ?bool = null,
    /// Capabilities specific to the showMessage request.
    show_message: ?ShowMessageRequestClientCapabilities = null,
    /// Capabilities specific to the showDocument request.
    show_document: ?ShowDocumentClientCapabilities = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// General client capabilities.
pub const GeneralClientCapabilities = struct {
    /// Client capability that signals how the client
    /// handles stale requests (e.g. a request
    /// for which the client will not process the response
    /// anymore since the information is outdated).
    stale_request_support: ?StaleRequestSupportOptions = null,
    /// Client capabilities specific to regular expressions.
    regular_expressions: ?RegularExpressionsClientCapabilities = null,
    /// Client capabilities specific to the client's markdown parser.
    markdown: ?MarkdownClientCapabilities = null,
    /// The position encodings supported by the client. Client and server
    /// have to agree on the same position encoding to ensure that offsets
    /// (e.g. character position in a line) are interpreted the same on both
    /// sides.
    ///
    /// To keep the protocol backwards compatible the following applies: if
    /// the value 'utf-16' is missing from the array of position encodings
    /// servers can assume that the client supports UTF-16. UTF-16 is
    /// therefore a mandatory encoding.
    ///
    /// If omitted it defaults to ['utf-16'].
    ///
    /// Implementation considerations: since the conversion from one encoding
    /// into another requires the content of the file / line the conversion
    /// is best done where the file is read which is usually on the server
    /// side.
    position_encodings: ?[]const PositionEncodingKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceFoldersServerCapabilities = struct {
    /// The server has support for workspace folders
    supported: ?bool = null,
    /// Whether the server wants to receive workspace folder
    /// change notifications.
    ///
    /// If a string is provided the string is treated as an ID
    /// under which the notification is registered on the client
    /// side. The ID can be used to unregister for these events
    /// using the `client/unregisterCapability` request.
    change_notifications: ?WorkspaceFoldersServerCapabilitiesChangeNotifications = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceFoldersServerCapabilitiesChangeNotifications = union(enum) {
    string: []const u8,
    boolean: bool,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Options for notifications/requests for user operations on files.
pub const FileOperationOptions = struct {
    /// The server is interested in receiving didCreateFiles notifications.
    did_create: ?FileOperationRegistrationOptions = null,
    /// The server is interested in receiving willCreateFiles requests.
    will_create: ?FileOperationRegistrationOptions = null,
    /// The server is interested in receiving didRenameFiles notifications.
    did_rename: ?FileOperationRegistrationOptions = null,
    /// The server is interested in receiving willRenameFiles requests.
    will_rename: ?FileOperationRegistrationOptions = null,
    /// The server is interested in receiving didDeleteFiles file notifications.
    did_delete: ?FileOperationRegistrationOptions = null,
    /// The server is interested in receiving willDeleteFiles file requests.
    will_delete: ?FileOperationRegistrationOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook cell text document filter denotes a cell text
/// document by different properties.
pub const NotebookCellTextDocumentFilter = struct {
    /// A filter that matches against the notebook
    /// containing the notebook cell. If a string
    /// value is provided it matches against the
    /// notebook type. '*' matches every notebook.
    notebook: NotebookCellTextDocumentFilterNotebook,
    /// A language id like `python`.
    ///
    /// Will be matched against the language id of the
    /// notebook cell document. '*' matches every language.
    language: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const NotebookCellTextDocumentFilterNotebook = union(enum) {
    string: []const u8,
    notebook_document_filter: NotebookDocumentFilter,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A relative pattern is a helper to construct glob patterns that are matched
/// relatively to a base URI. The common value for a `baseUri` is a workspace
/// folder root, but it can be another absolute URI as well.
pub const RelativePattern = struct {
    /// A workspace folder or a base URI to which this pattern will be matched
    /// against relatively.
    base_uri: RelativePatternBaseUri,
    /// The actual glob pattern;
    pattern: Pattern,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const RelativePatternBaseUri = union(enum) {
    workspace_folder: WorkspaceFolder,
    uri: Uri,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook document filter where `notebookType` is required field.
pub const NotebookDocumentFilterNotebookType = struct {
    /// The type of the enclosing notebook.
    notebook_type: []const u8,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: ?[]const u8 = null,
    /// A glob pattern.
    pattern: ?GlobPattern = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook document filter where `scheme` is required field.
pub const NotebookDocumentFilterScheme = struct {
    /// The type of the enclosing notebook.
    notebook_type: ?[]const u8 = null,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: []const u8,
    /// A glob pattern.
    pattern: ?GlobPattern = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook document filter where `pattern` is required field.
pub const NotebookDocumentFilterPattern = struct {
    /// The type of the enclosing notebook.
    notebook_type: ?[]const u8 = null,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: ?[]const u8 = null,
    /// A glob pattern.
    pattern: GlobPattern,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A change describing how to move a `NotebookCell`
/// array from state S to S'.
pub const NotebookCellArrayChange = struct {
    /// The start oftest of the cell that changed.
    start: u32,
    /// The deleted cells
    delete_count: u32,
    /// The new cells, if any
    cells: ?[]const NotebookCell = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceEditClientCapabilities = struct {
    /// The client supports versioned document changes in `WorkspaceEdit`s
    document_changes: ?bool = null,
    /// The resource operations the client supports. Clients should at least
    /// support 'create', 'rename' and 'delete' files and folders.
    resource_operations: ?[]const ResourceOperationKind = null,
    /// The failure handling strategy of a client if applying the workspace edit
    /// fails.
    failure_handling: ?FailureHandlingKind = null,
    /// Whether the client normalizes line endings to the client specific
    /// setting.
    /// If set to `true` the client will normalize line ending characters
    /// in a workspace edit to the client-specified new line
    /// character.
    normalizes_line_endings: ?bool = null,
    /// Whether the client in general supports change annotations on text edits,
    /// create file, rename file and delete file changes.
    change_annotation_support: ?ChangeAnnotationsSupportOptions = null,
    /// Whether the client supports `WorkspaceEditMetadata` in `WorkspaceEdit`s.
    metadata_support: ?bool = null,
    /// Whether the client supports snippets as text edits.
    snippet_edit_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DidChangeConfigurationClientCapabilities = struct {
    /// Did change configuration notification supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DidChangeWatchedFilesClientCapabilities = struct {
    /// Did change watched files notification supports dynamic registration. Please note
    /// that the current protocol doesn't support static configuration for file changes
    /// from the server side.
    dynamic_registration: ?bool = null,
    /// Whether the client has support for RelativePattern relative pattern
    /// or not.
    relative_pattern_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities for a WorkspaceSymbolRequest.
pub const WorkspaceSymbolClientCapabilities = struct {
    /// Symbol request supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Specific capabilities for the `SymbolKind` in the `workspace/symbol` request.
    symbol_kind: ?ClientSymbolKindOptions = null,
    /// The client supports tags on `SymbolInformation`.
    /// Clients supporting tags have to handle unknown tags gracefully.
    tag_support: ?ClientSymbolTagOptions = null,
    /// The client support partial workspace symbols. The client will send the
    /// request `workspaceSymbol/resolve` to the server to resolve additional
    /// properties.
    resolve_support: ?ClientSymbolResolveOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The client capabilities of a ExecuteCommandRequest.
pub const ExecuteCommandClientCapabilities = struct {
    /// Execute command supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from
    /// the server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// semantic tokens currently shown. It should be used with absolute care
    /// and is useful for situation where a server for example detects a project
    /// wide change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CodeLensWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from the
    /// server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// code lenses currently shown. It should be used with absolute care and is
    /// useful for situation where a server for example detect a project wide
    /// change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Capabilities relating to events from file operations by the user in the client.
///
/// These events do not come from the file system, they come from user operations
/// like renaming a file in the UI.
pub const FileOperationClientCapabilities = struct {
    /// Whether the client supports dynamic registration for file requests/notifications.
    dynamic_registration: ?bool = null,
    /// The client has support for sending didCreateFiles notifications.
    did_create: ?bool = null,
    /// The client has support for sending willCreateFiles requests.
    will_create: ?bool = null,
    /// The client has support for sending didRenameFiles notifications.
    did_rename: ?bool = null,
    /// The client has support for sending willRenameFiles requests.
    will_rename: ?bool = null,
    /// The client has support for sending didDeleteFiles notifications.
    did_delete: ?bool = null,
    /// The client has support for sending willDeleteFiles requests.
    will_delete: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client workspace capabilities specific to inline values.
pub const InlineValueWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from the
    /// server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// inline values currently shown. It should be used with absolute care and is
    /// useful for situation where a server for example detects a project wide
    /// change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client workspace capabilities specific to inlay hints.
pub const InlayHintWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from
    /// the server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// inlay hints currently shown. It should be used with absolute care and
    /// is useful for situation where a server for example detects a project wide
    /// change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Workspace client capabilities specific to diagnostic pull requests.
pub const DiagnosticWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from
    /// the server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// pulled diagnostics currently shown. It should be used with absolute care and
    /// is useful for situation where a server for example detects a project wide
    /// change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client workspace capabilities specific to folding ranges
pub const FoldingRangeWorkspaceClientCapabilities = struct {
    /// Whether the client implementation supports a refresh request sent from the
    /// server to the client.
    ///
    /// Note that this event is global and will force the client to refresh all
    /// folding ranges currently shown. It should be used with absolute care and is
    /// useful for situation where a server for example detects a project wide
    /// change that requires such a calculation.
    refresh_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities for a text document content provider.
pub const TextDocumentContentClientCapabilities = struct {
    /// Text document content provider supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentSyncClientCapabilities = struct {
    /// Whether text document synchronization supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// The client supports sending will save notifications.
    will_save: ?bool = null,
    /// The client supports sending a will save request and
    /// waits for a response providing text edits which will
    /// be applied to the document before it is saved.
    will_save_wait_until: ?bool = null,
    /// The client supports did save notifications.
    did_save: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TextDocumentFilterClientCapabilities = struct {
    /// The client supports Relative Patterns.
    relative_pattern_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Completion client capabilities
pub const CompletionClientCapabilities = struct {
    /// Whether completion supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// The client supports the following `CompletionItem` specific
    /// capabilities.
    completion_item: ?ClientCompletionItemOptions = null,
    /// The client supports the following completion item kinds.
    completion_item_kind: ?ClientCompletionItemOptionsKind = null,
    /// Defines how the client handles whitespace and indentation
    /// when accepting a completion item that uses multi line
    /// text in either `insertText` or `textEdit`.
    insert_text_mode: ?InsertTextMode = null,
    /// The client supports to send additional context information for a
    /// `textDocument/completion` request.
    context_support: ?bool = null,
    /// The client supports the following `CompletionList` specific
    /// capabilities.
    completion_list: ?CompletionListCapabilities = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const HoverClientCapabilities = struct {
    /// Whether hover supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Client supports the following content formats for the content
    /// property. The order describes the preferred format of the client.
    content_format: ?[]const MarkupKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client Capabilities for a SignatureHelpRequest.
pub const SignatureHelpClientCapabilities = struct {
    /// Whether signature help supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// The client supports the following `SignatureInformation`
    /// specific properties.
    signature_information: ?ClientSignatureInformationOptions = null,
    /// The client supports to send additional context information for a
    /// `textDocument/signatureHelp` request. A client that opts into
    /// contextSupport will also support the `retriggerCharacters` on
    /// `SignatureHelpOptions`.
    context_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DeclarationClientCapabilities = struct {
    /// Whether declaration supports dynamic registration. If this is set to `true`
    /// the client supports the new `DeclarationRegistrationOptions` return value
    /// for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// The client supports additional metadata in the form of declaration links.
    link_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client Capabilities for a DefinitionRequest.
pub const DefinitionClientCapabilities = struct {
    /// Whether definition supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// The client supports additional metadata in the form of definition links.
    link_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Since 3.6.0
pub const TypeDefinitionClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `TypeDefinitionRegistrationOptions` return value
    /// for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// The client supports additional metadata in the form of definition links.
    ///
    /// Since 3.14.0
    link_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ImplementationClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `ImplementationRegistrationOptions` return value
    /// for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// The client supports additional metadata in the form of definition links.
    link_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client Capabilities for a ReferencesRequest.
pub const ReferenceClientCapabilities = struct {
    /// Whether references supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client Capabilities for a DocumentHighlightRequest.
pub const DocumentHighlightClientCapabilities = struct {
    /// Whether document highlight supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client Capabilities for a DocumentSymbolRequest.
pub const DocumentSymbolClientCapabilities = struct {
    /// Whether document symbol supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Specific capabilities for the `SymbolKind` in the
    /// `textDocument/documentSymbol` request.
    symbol_kind: ?ClientSymbolKindOptions = null,
    /// The client supports hierarchical document symbols.
    hierarchical_document_symbol_support: ?bool = null,
    /// The client supports tags on `SymbolInformation`. Tags are supported on
    /// `DocumentSymbol` if `hierarchicalDocumentSymbolSupport` is set to true.
    /// Clients supporting tags have to handle unknown tags gracefully.
    tag_support: ?ClientSymbolTagOptions = null,
    /// The client supports an additional label presented in the UI when
    /// registering a document symbol provider.
    label_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The Client Capabilities of a CodeActionRequest.
pub const CodeActionClientCapabilities = struct {
    /// Whether code action supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// The client support code action literals of type `CodeAction` as a valid
    /// response of the `textDocument/codeAction` request. If the property is not
    /// set the request can only return `Command` literals.
    code_action_literal_support: ?ClientCodeActionLiteralOptions = null,
    /// Whether code action supports the `isPreferred` property.
    is_preferred_support: ?bool = null,
    /// Whether code action supports the `disabled` property.
    disabled_support: ?bool = null,
    /// Whether code action supports the `data` property which is
    /// preserved between a `textDocument/codeAction` and a
    /// `codeAction/resolve` request.
    data_support: ?bool = null,
    /// Whether the client supports resolving additional code action
    /// properties via a separate `codeAction/resolve` request.
    resolve_support: ?ClientCodeActionResolveOptions = null,
    /// Whether the client honors the change annotations in
    /// text edits and resource operations returned via the
    /// `CodeAction#edit` property by for example presenting
    /// the workspace edit in the user interface and asking
    /// for confirmation.
    honors_change_annotations: ?bool = null,
    /// Whether the client supports documentation for a class of
    /// code actions.
    documentation_support: ?bool = null,
    /// Client supports the tag property on a code action. Clients
    /// supporting tags have to handle unknown tags gracefully.
    tag_support: ?CodeActionTagOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The client capabilities  of a CodeLensRequest.
pub const CodeLensClientCapabilities = struct {
    /// Whether code lens supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Whether the client supports resolving additional code lens
    /// properties via a separate `codeLens/resolve` request.
    resolve_support: ?ClientCodeLensResolveOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The client capabilities of a DocumentLinkRequest.
pub const DocumentLinkClientCapabilities = struct {
    /// Whether document link supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Whether the client supports the `tooltip` property on `DocumentLink`.
    tooltip_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DocumentColorClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `DocumentColorRegistrationOptions` return value
    /// for the corresponding server capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities of a DocumentFormattingRequest.
pub const DocumentFormattingClientCapabilities = struct {
    /// Whether formatting supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities of a DocumentRangeFormattingRequest.
pub const DocumentRangeFormattingClientCapabilities = struct {
    /// Whether range formatting supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Whether the client supports formatting multiple ranges at once.
    ranges_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities of a DocumentOnTypeFormattingRequest.
pub const DocumentOnTypeFormattingClientCapabilities = struct {
    /// Whether on type formatting supports dynamic registration.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const RenameClientCapabilities = struct {
    /// Whether rename supports dynamic registration.
    dynamic_registration: ?bool = null,
    /// Client supports testing for validity of rename operations
    /// before execution.
    prepare_support: ?bool = null,
    /// Client supports the default behavior result.
    ///
    /// The value indicates the default behavior used by the
    /// client.
    prepare_support_default_behavior: ?PrepareSupportDefaultBehavior = null,
    /// Whether the client honors the change annotations in
    /// text edits and resource operations returned via the
    /// rename request's workspace edit by for example presenting
    /// the workspace edit in the user interface and asking
    /// for confirmation.
    honors_change_annotations: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const FoldingRangeClientCapabilities = struct {
    /// Whether implementation supports dynamic registration for folding range
    /// providers. If this is set to `true` the client supports the new
    /// `FoldingRangeRegistrationOptions` return value for the corresponding
    /// server capability as well.
    dynamic_registration: ?bool = null,
    /// The maximum number of folding ranges that the client prefers to receive
    /// per document. The value serves as a hint, servers are free to follow the
    /// limit.
    range_limit: ?u32 = null,
    /// If set, the client signals that it only supports folding complete lines.
    /// If set, client will ignore specified `startCharacter` and `endCharacter`
    /// properties in a FoldingRange.
    line_folding_only: ?bool = null,
    /// Specific options for the folding range kind.
    folding_range_kind: ?ClientFoldingRangeKindOptions = null,
    /// Specific options for the folding range.
    folding_range: ?ClientFoldingRangeOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SelectionRangeClientCapabilities = struct {
    /// Whether implementation supports dynamic registration for selection range providers. If this is set to `true`
    /// the client supports the new `SelectionRangeRegistrationOptions` return value for the corresponding server
    /// capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The publish diagnostic client capabilities.
pub const PublishDiagnosticsClientCapabilities = struct {
    /// Whether the client interprets the version property of the
    /// `textDocument/publishDiagnostics` notification's parameter.
    version_support: ?bool = null,
    /// Whether the clients accepts diagnostics with related information.
    related_information: ?bool = null,
    /// Client supports the tag property to provide meta data about a diagnostic.
    /// Clients supporting tags have to handle unknown tags gracefully.
    tag_support: ?ClientDiagnosticsTagOptions = null,
    /// Client supports a codeDescription property
    code_description_support: ?bool = null,
    /// Whether code action supports the `data` property which is
    /// preserved between a `textDocument/publishDiagnostics` and
    /// `textDocument/codeAction` request.
    data_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CallHierarchyClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// Which requests the client supports and might send to the server
    /// depending on the server's capability. Please note that clients might not
    /// show semantic tokens or degrade some of the user experience if a range
    /// or full request is advertised by the client but not provided by the
    /// server. If for example the client capability `requests.full` and
    /// `request.range` are both set to true but the server only provides a
    /// range provider the client might not render a minimap correctly or might
    /// even decide to not show any semantic tokens at all.
    requests: ClientSemanticTokensRequestOptions,
    /// The token types that the client supports.
    token_types: []const []const u8,
    /// The token modifiers that the client supports.
    token_modifiers: []const []const u8,
    /// The token formats the clients supports.
    formats: []const TokenFormat,
    /// Whether the client supports tokens that can overlap each other.
    overlapping_token_support: ?bool = null,
    /// Whether the client supports tokens that can span multiple lines.
    multiline_token_support: ?bool = null,
    /// Whether the client allows the server to actively cancel a
    /// semantic token request, e.g. supports returning
    /// LSPErrorCodes.ServerCancelled. If a server does the client
    /// needs to retrigger the request.
    server_cancel_support: ?bool = null,
    /// Whether the client uses semantic tokens to augment existing
    /// syntax tokens. If set to `true` client side created syntax
    /// tokens and semantic tokens are both used for colorization. If
    /// set to `false` the client only uses the returned semantic tokens
    /// for colorization.
    ///
    /// If the value is `undefined` then the client behavior is not
    /// specified.
    augments_syntax_tokens: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities for the linked editing range request.
pub const LinkedEditingRangeClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to the moniker request.
pub const MonikerClientCapabilities = struct {
    /// Whether moniker supports dynamic registration. If this is set to `true`
    /// the client supports the new `MonikerRegistrationOptions` return value
    /// for the corresponding server capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeHierarchyClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to inline values.
pub const InlineValueClientCapabilities = struct {
    /// Whether implementation supports dynamic registration for inline value providers.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inlay hint client capabilities.
pub const InlayHintClientCapabilities = struct {
    /// Whether inlay hints support dynamic registration.
    dynamic_registration: ?bool = null,
    /// Indicates which properties a client can resolve lazily on an inlay
    /// hint.
    resolve_support: ?ClientInlayHintResolveOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to diagnostic pull requests.
pub const DiagnosticClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is set to `true`
    /// the client supports the new `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// Whether the clients supports related documents for document diagnostic pulls.
    related_document_support: ?bool = null,
    /// Whether the client supports `MarkupContent` in diagnostic messages.
    markup_message_support: ?bool = null,
    /// Whether the clients accepts diagnostics with related information.
    related_information: ?bool = null,
    /// Client supports the tag property to provide meta data about a diagnostic.
    /// Clients supporting tags have to handle unknown tags gracefully.
    tag_support: ?ClientDiagnosticsTagOptions = null,
    /// Client supports a codeDescription property
    code_description_support: ?bool = null,
    /// Whether code action supports the `data` property which is
    /// preserved between a `textDocument/publishDiagnostics` and
    /// `textDocument/codeAction` request.
    data_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to inline completions.
pub const InlineCompletionClientCapabilities = struct {
    /// Whether implementation supports dynamic registration for inline completion providers.
    dynamic_registration: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Notebook specific client capabilities.
pub const NotebookDocumentSyncClientCapabilities = struct {
    /// Whether implementation supports dynamic registration. If this is
    /// set to `true` the client supports the new
    /// `(TextDocumentRegistrationOptions & StaticRegistrationOptions)`
    /// return value for the corresponding server capability as well.
    dynamic_registration: ?bool = null,
    /// The client supports sending execution summary data per cell.
    execution_summary_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Show message request client capabilities
pub const ShowMessageRequestClientCapabilities = struct {
    /// Capabilities specific to the `MessageActionItem` type.
    message_action_item: ?ClientShowMessageActionItemOptions = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities for the showDocument request.
pub const ShowDocumentClientCapabilities = struct {
    /// The client has support for the showDocument
    /// request.
    support: bool,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const StaleRequestSupportOptions = struct {
    /// The client will actively cancel the request.
    cancel: bool,
    /// The list of requests for which the client
    /// will retry the request if it receives a
    /// response with error code `ContentModified`
    retry_on_content_modified: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to regular expressions.
pub const RegularExpressionsClientCapabilities = struct {
    /// The engine's name.
    engine: RegularExpressionEngineKind,
    /// The engine's version.
    version: ?[]const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Client capabilities specific to the used markdown parser.
pub const MarkdownClientCapabilities = struct {
    /// The name of the parser.
    parser: []const u8,
    /// The version of the parser.
    version: ?[]const u8 = null,
    /// A list of HTML tags that the client allows / supports in
    /// Markdown.
    allowed_tags: ?[]const []const u8 = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document filter where `language` is required field.
pub const TextDocumentFilterLanguage = struct {
    /// A language id, like `typescript`.
    language: []const u8,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: ?[]const u8 = null,
    /// A glob pattern, like **​/*.{ts,js}. See TextDocumentFilter for examples.
    ///
    /// relative patterns depends on the client capability
    /// `textDocuments.filters.relativePatternSupport`.
    pattern: ?GlobPattern = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document filter where `scheme` is required field.
pub const TextDocumentFilterScheme = struct {
    /// A language id, like `typescript`.
    language: ?[]const u8 = null,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: []const u8,
    /// A glob pattern, like **​/*.{ts,js}. See TextDocumentFilter for examples.
    ///
    /// relative patterns depends on the client capability
    /// `textDocuments.filters.relativePatternSupport`.
    pattern: ?GlobPattern = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document filter where `pattern` is required field.
pub const TextDocumentFilterPattern = struct {
    /// A language id, like `typescript`.
    language: ?[]const u8 = null,
    /// A Uri scheme, like `file` or `untitled`.
    scheme: ?[]const u8 = null,
    /// A glob pattern, like **​/*.{ts,js}. See TextDocumentFilter for examples.
    ///
    /// relative patterns depends on the client capability
    /// `textDocuments.filters.relativePatternSupport`.
    pattern: GlobPattern,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ChangeAnnotationsSupportOptions = struct {
    /// Whether the client groups edits with equal labels into tree nodes,
    /// for instance all edits labelled with "Changes in Strings" would
    /// be a tree node.
    groups_on_label: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSymbolKindOptions = struct {
    /// The symbol kind values the client supports. When this
    /// property exists the client also guarantees that it will
    /// handle values outside its set gracefully and falls back
    /// to a default value when unknown.
    ///
    /// If this property is not present the client only supports
    /// the symbol kinds from `File` to `Array` as defined in
    /// the initial version of the protocol.
    value_set: ?[]const SymbolKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSymbolTagOptions = struct {
    /// The tags supported by the client.
    value_set: []const SymbolTag,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSymbolResolveOptions = struct {
    /// The properties that a client can resolve lazily. Usually
    /// `location.range`
    properties: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCompletionItemOptions = struct {
    /// Client supports snippets as insert text.
    ///
    /// A snippet can define tab stops and placeholders with `$1`, `$2`
    /// and `${3:foo}`. `$0` defines the final tab stop, it defaults to
    /// the end of the snippet. Placeholders with equal identifiers are linked,
    /// that is typing in one will update others too.
    snippet_support: ?bool = null,
    /// Client supports commit characters on a completion item.
    commit_characters_support: ?bool = null,
    /// Client supports the following content formats for the documentation
    /// property. The order describes the preferred format of the client.
    documentation_format: ?[]const MarkupKind = null,
    /// Client supports the deprecated property on a completion item.
    deprecated_support: ?bool = null,
    /// Client supports the preselect property on a completion item.
    preselect_support: ?bool = null,
    /// Client supports the tag property on a completion item. Clients supporting
    /// tags have to handle unknown tags gracefully. Clients especially need to
    /// preserve unknown tags when sending a completion item back to the server in
    /// a resolve call.
    tag_support: ?CompletionItemTagOptions = null,
    /// Client support insert replace edit to control different behavior if a
    /// completion item is inserted in the text or should replace text.
    insert_replace_support: ?bool = null,
    /// Indicates which properties a client can resolve lazily on a completion
    /// item. Before version 3.16.0 only the predefined properties `documentation`
    /// and `details` could be resolved lazily.
    resolve_support: ?ClientCompletionItemResolveOptions = null,
    /// The client supports the `insertTextMode` property on
    /// a completion item to override the whitespace handling mode
    /// as defined by the client (see `insertTextMode`).
    insert_text_mode_support: ?ClientCompletionItemInsertTextModeOptions = null,
    /// The client has support for completion item label
    /// details (see also `CompletionItemLabelDetails`).
    label_details_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCompletionItemOptionsKind = struct {
    /// The completion item kind values the client supports. When this
    /// property exists the client also guarantees that it will
    /// handle values outside its set gracefully and falls back
    /// to a default value when unknown.
    ///
    /// If this property is not present the client only supports
    /// the completion items kinds from `Text` to `Reference` as defined in
    /// the initial version of the protocol.
    value_set: ?[]const CompletionItemKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The client supports the following `CompletionList` specific
/// capabilities.
pub const CompletionListCapabilities = struct {
    /// The client supports the following itemDefaults on
    /// a completion list.
    ///
    /// The value lists the supported property names of the
    /// `CompletionList.itemDefaults` object. If omitted
    /// no properties are supported.
    item_defaults: ?[]const []const u8 = null,
    /// Specifies whether the client supports `CompletionList.applyKind` to
    /// indicate how supported values from `completionList.itemDefaults`
    /// and `completion` will be combined.
    ///
    /// If a client supports `applyKind` it must support it for all fields
    /// that it supports that are listed in `CompletionList.applyKind`. This
    /// means when clients add support for new/future fields in completion
    /// items the MUST also support merge for them if those fields are
    /// defined in `CompletionList.applyKind`.
    apply_kind_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSignatureInformationOptions = struct {
    /// Client supports the following content formats for the documentation
    /// property. The order describes the preferred format of the client.
    documentation_format: ?[]const MarkupKind = null,
    /// Client capabilities specific to parameter information.
    parameter_information: ?ClientSignatureParameterInformationOptions = null,
    /// The client supports the `activeParameter` property on `SignatureInformation`
    /// literal.
    active_parameter_support: ?bool = null,
    /// The client supports the `activeParameter` property on
    /// `SignatureHelp`/`SignatureInformation` being set to `null` to
    /// indicate that no parameter should be active.
    no_active_parameter_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCodeActionLiteralOptions = struct {
    /// The code action kind is support with the following value
    /// set.
    code_action_kind: ClientCodeActionKindOptions,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCodeActionResolveOptions = struct {
    /// The properties that a client can resolve lazily.
    properties: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CodeActionTagOptions = struct {
    /// The tags supported by the client.
    value_set: []const CodeActionTag,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCodeLensResolveOptions = struct {
    /// The properties that a client can resolve lazily.
    properties: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientFoldingRangeKindOptions = struct {
    /// The folding range kind values the client supports. When this
    /// property exists the client also guarantees that it will
    /// handle values outside its set gracefully and falls back
    /// to a default value when unknown.
    value_set: ?[]const FoldingRangeKind = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientFoldingRangeOptions = struct {
    /// If set, the client signals that it supports setting collapsedText on
    /// folding ranges to display custom labels instead of the default text.
    collapsed_text: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// General diagnostics capabilities for pull and push model.
pub const DiagnosticsCapabilities = struct {
    /// Whether the clients accepts diagnostics with related information.
    related_information: ?bool = null,
    /// Client supports the tag property to provide meta data about a diagnostic.
    /// Clients supporting tags have to handle unknown tags gracefully.
    tag_support: ?ClientDiagnosticsTagOptions = null,
    /// Client supports a codeDescription property
    code_description_support: ?bool = null,
    /// Whether code action supports the `data` property which is
    /// preserved between a `textDocument/publishDiagnostics` and
    /// `textDocument/codeAction` request.
    data_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSemanticTokensRequestOptions = struct {
    /// The client will send the `textDocument/semanticTokens/range` request if
    /// the server provides a corresponding handler.
    range: ?ClientSemanticTokensRequestOptionsRange = null,
    /// The client will send the `textDocument/semanticTokens/full` request if
    /// the server provides a corresponding handler.
    full: ?ClientSemanticTokensRequestOptionsFull = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSemanticTokensRequestOptionsFull = union(enum) {
    boolean: bool,
    client_semantic_tokens_request_full_delta: ClientSemanticTokensRequestFullDelta,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSemanticTokensRequestOptionsRange = union(enum) {
    boolean: bool,
    empty: struct {},

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientInlayHintResolveOptions = struct {
    /// The properties that a client can resolve lazily.
    properties: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientShowMessageActionItemOptions = struct {
    /// Whether the client supports additional attributes which
    /// are preserved and send back to the server in the
    /// request's response.
    additional_properties_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CompletionItemTagOptions = struct {
    /// The tags supported by the client.
    value_set: []const CompletionItemTag,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCompletionItemResolveOptions = struct {
    /// The properties that a client can resolve lazily.
    properties: []const []const u8,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCompletionItemInsertTextModeOptions = struct {
    value_set: []const InsertTextMode,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSignatureParameterInformationOptions = struct {
    /// The client supports processing label offsets instead of a
    /// simple label string.
    label_offset_support: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientCodeActionKindOptions = struct {
    /// The code action kind values the client supports. When this
    /// property exists the client also guarantees that it will
    /// handle values outside its set gracefully and falls back
    /// to a default value when unknown.
    value_set: []const CodeActionKind,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientDiagnosticsTagOptions = struct {
    /// The tags supported by the client.
    value_set: []const DiagnosticTag,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ClientSemanticTokensRequestFullDelta = struct {
    /// The client will send the `textDocument/semanticTokens/full/delta` request if
    /// the server provides a corresponding handler.
    delta: ?bool = null,

    pub const strand = .{ .rename_all = .camel_case };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The definition of a symbol represented as one or many locations.
/// For most programming languages there is only one location at which a symbol is
/// defined.
///
/// Servers should prefer returning `DefinitionLink` over `Definition` if supported
/// by the client.
pub const Definition = union(enum) {
    location: Location,
    location_array: []const Location,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Information about where a symbol is defined.
///
/// Provides additional metadata over normal location definitions, including the range of
/// the defining symbol
pub const DefinitionLink = LocationLink;

/// LSP arrays.
pub const LspArray = []const Raw;

/// The LSP any type.
/// Please note that strictly speaking a property with the value `undefined`
/// can't be converted into JSON preserving the property name. However for
/// convenience it is allowed and assumed that all these properties are
/// optional as well.
pub const LspAny = Raw;

/// The declaration of a symbol representation as one or many locations.
pub const Declaration = union(enum) {
    location: Location,
    location_array: []const Location,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Information about where a symbol is declared.
///
/// Provides additional metadata over normal location declarations, including the range of
/// the declaring symbol.
///
/// Servers should prefer returning `DeclarationLink` over `Declaration` if supported
/// by the client.
pub const DeclarationLink = LocationLink;

/// Inline value information can be provided by different means:
/// - directly as a text value (class InlineValueText).
/// - as a name to use for a variable lookup (class InlineValueVariableLookup)
/// - as an evaluatable expression (class InlineValueEvaluatableExpression)
/// The InlineValue types combines all inline value types into one type.
pub const InlineValue = union(enum) {
    inline_value_text: InlineValueText,
    inline_value_variable_lookup: InlineValueVariableLookup,
    inline_value_evaluatable_expression: InlineValueEvaluatableExpression,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        inline_value_text: InlineValueText,
        inline_value_variable_lookup: InlineValueVariableLookup,
        not_text: fields.Has("text"),
        not_case_sensitive_lookup: fields.Has("caseSensitiveLookup"),
        inline_value_evaluatable_expression: InlineValueEvaluatableExpression,

        pub const strand = .{ .untagged = true };
    };
};

/// The result of a document diagnostic pull request. A report can
/// either be a full report containing all diagnostics for the
/// requested document or an unchanged report indicating that nothing
/// has changed in terms of diagnostics in comparison to the last
/// pull request.
pub const DocumentDiagnosticReport = union(enum) {
    related_full_document_diagnostic_report: RelatedFullDocumentDiagnosticReport,
    related_unchanged_document_diagnostic_report: RelatedUnchangedDocumentDiagnosticReport,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The document diagnostic report used when reporting partial result.
///
/// When using partial results, the first literal sent needs to be a
/// DocumentDiagnosticReport providing the diagnostics on the document
/// followed by n DocumentDiagnosticReportPartialResult literals providing
/// the diagnostics for related documents.
///
/// ```
/// DocumentDiagnosticReport
/// DocumentDiagnosticReportPartialResult
/// DocumentDiagnosticReportPartialResult
/// ...
/// ```
pub const DocumentDiagnosticReportProgress = union(enum) {
    document_diagnostic_report: DocumentDiagnosticReport,
    document_diagnostic_report_partial_result: DocumentDiagnosticReportPartialResult,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        document_diagnostic_report: DocumentDiagnosticReport,
        not_items: fields.Has("items"),
        not_result_id: fields.Has("resultId"),
        document_diagnostic_report_partial_result: DocumentDiagnosticReportPartialResult,

        pub const strand = .{ .untagged = true };
    };
};

pub const PrepareRenameResult = union(enum) {
    range: Range,
    prepare_rename_placeholder: PrepareRenamePlaceholder,
    prepare_rename_default_behavior: PrepareRenameDefaultBehavior,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ProgressToken = union(enum) {
    integer: i32,
    string: []const u8,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// An identifier to refer to a change annotation stored with a workspace edit.
pub const ChangeAnnotationIdentifier = []const u8;

/// A workspace diagnostic document report.
pub const WorkspaceDocumentDiagnosticReport = union(enum) {
    workspace_full_document_diagnostic_report: WorkspaceFullDocumentDiagnosticReport,
    workspace_unchanged_document_diagnostic_report: WorkspaceUnchangedDocumentDiagnosticReport,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document selector is the combination of one or many document filters.
///
/// Example: `let sel:DocumentSelector = [{ language: 'typescript' }, { language: 'json', pattern: '**∕tsconfig.json' }]`;
///
/// The use of a string as a document filter is deprecated @since 3.16.0.
pub const DocumentSelector = []const DocumentFilter;

/// An event describing a change to a text document. If only a text is provided
/// it is considered to be the full content of the document.
pub const TextDocumentContentChangeEvent = union(enum) {
    text_document_content_change_partial: TextDocumentContentChangePartial,
    text_document_content_change_whole_document: TextDocumentContentChangeWholeDocument,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        text_document_content_change_partial: TextDocumentContentChangePartial,
        not_range: fields.Has("range"),
        text_document_content_change_whole_document: TextDocumentContentChangeWholeDocument,

        pub const strand = .{ .untagged = true };
    };
};

/// MarkedString can be used to render human readable text. It is either a markdown string
/// or a code-block that provides a language and a code snippet. The language identifier
/// is semantically equal to the optional language identifier in fenced code blocks in GitHub
/// issues. See https://help.github.com/articles/creating-and-highlighting-code-blocks/#syntax-highlighting
///
/// The pair of a language and a value is an equivalent to markdown:
/// ```${language}
/// ${value}
/// ```
///
/// Note that markdown strings will be sanitized - that means html will be escaped.
/// The protocol has deprecated it: use MarkupContent instead.
pub const MarkedString = union(enum) {
    string: []const u8,
    marked_string_with_language: MarkedStringWithLanguage,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// LSP object definition.
pub const LspObject = Raw;

/// A document filter describes a top level text document or
/// a notebook cell document.
pub const DocumentFilter = union(enum) {
    notebook_cell_text_document_filter: NotebookCellTextDocumentFilter,
    text_document_filter: TextDocumentFilter,
    string: []const u8,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
    pub const strand_form: described.Form = .{ .choice = Read };
    const Read = union(enum) {
        notebook_cell_text_document_filter: NotebookCellTextDocumentFilter,
        not_notebook: fields.Has("notebook"),
        text_document_filter: TextDocumentFilter,
        string: []const u8,

        pub const strand = .{ .untagged = true };
    };
};

/// The glob pattern. Either a string pattern or a relative pattern.
pub const GlobPattern = union(enum) {
    pattern: Pattern,
    relative_pattern: RelativePattern,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook document filter denotes a notebook document by
/// different properties. The properties will be match
/// against the notebook's URI (same as with documents)
pub const NotebookDocumentFilter = union(enum) {
    notebook_document_filter_notebook_type: NotebookDocumentFilterNotebookType,
    notebook_document_filter_scheme: NotebookDocumentFilterScheme,
    notebook_document_filter_pattern: NotebookDocumentFilterPattern,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document filter denotes a document by different properties like
/// the language, the scheme of
/// its resource, or a glob-pattern that is applied to the path.
///
/// Glob patterns can have the following syntax:
/// - `*` to match zero or more characters in a path segment
/// - `?` to match on one character in a path segment
/// - `**` to match any number of path segments, including none
/// - `{}` to group sub patterns into an OR expression. (e.g. `**​/*.{ts,js}` matches all TypeScript and JavaScript files)
/// - `[]` to declare a range of characters to match in a path segment (e.g., `example.[0-9]` to match on `example.0`, `example.1`, …)
/// - `[!...]` to negate a range of characters to match in a path segment (e.g., `example.[!0-9]` to match on `example.a`, `example.b`, but not `example.0`)
///
/// Example: A language filter that applies to typescript files on disk: `{ language: 'typescript', scheme: 'file' }`
/// Example: A language filter that applies to all package.json paths: `{ language: 'json', pattern: '**package.json' }`
pub const TextDocumentFilter = union(enum) {
    text_document_filter_language: TextDocumentFilterLanguage,
    text_document_filter_scheme: TextDocumentFilterScheme,
    text_document_filter_pattern: TextDocumentFilterPattern,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The glob pattern to watch relative to the base path. Glob patterns can have the following syntax:
/// - `*` to match zero or more characters in a path segment
/// - `?` to match on one character in a path segment
/// - `**` to match any number of path segments, including none
/// - `{}` to group conditions (e.g. `**​/*.{ts,js}` matches all TypeScript and JavaScript files)
/// - `[]` to declare a range of characters to match in a path segment (e.g., `example.[0-9]` to match on `example.0`, `example.1`, …)
/// - `[!...]` to negate a range of characters to match in a path segment (e.g., `example.[!0-9]` to match on `example.a`, `example.b`, but not `example.0`)
pub const Pattern = []const u8;

pub const RegularExpressionEngineKind = []const u8;

/// A set of predefined token types. This set is not fixed
/// an clients can specify additional token types via the
/// corresponding client capabilities.
pub const SemanticTokenTypes = union(enum) {
    namespace,
    /// Represents a generic type. Acts as a fallback for types which can't be mapped to
    /// a specific type like class or enum.
    type,
    class,
    @"enum",
    interface,
    @"struct",
    type_parameter,
    parameter,
    variable,
    property,
    enum_member,
    event,
    function,
    method,
    macro,
    keyword,
    modifier,
    comment,
    string,
    number,
    regexp,
    operator,
    decorator,
    label,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(SemanticTokenTypes, &.{
        "namespace",
        "type",
        "class",
        "enum",
        "interface",
        "struct",
        "typeParameter",
        "parameter",
        "variable",
        "property",
        "enumMember",
        "event",
        "function",
        "method",
        "macro",
        "keyword",
        "modifier",
        "comment",
        "string",
        "number",
        "regexp",
        "operator",
        "decorator",
        "label",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A set of predefined token modifiers. This set is not fixed
/// an clients can specify additional token types via the
/// corresponding client capabilities.
pub const SemanticTokenModifiers = union(enum) {
    declaration,
    definition,
    readonly,
    static,
    deprecated,
    abstract,
    async,
    modification,
    documentation,
    default_library,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(SemanticTokenModifiers, &.{
        "declaration",
        "definition",
        "readonly",
        "static",
        "deprecated",
        "abstract",
        "async",
        "modification",
        "documentation",
        "defaultLibrary",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The document diagnostic report kinds.
pub const DocumentDiagnosticReportKind = union(enum) {
    /// A diagnostic report with a full
    /// set of problems.
    full,
    /// A report indicating that the last
    /// returned report is still accurate.
    unchanged,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(DocumentDiagnosticReportKind, &.{
        "full",
        "unchanged",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Predefined error codes.
pub const ErrorCodes = struct {
    pub const parse_error: Code = @fromBackingInt(-32700);
    pub const invalid_request: Code = @fromBackingInt(-32600);
    pub const method_not_found: Code = @fromBackingInt(-32601);
    pub const invalid_params: Code = @fromBackingInt(-32602);
    pub const internal_error: Code = @fromBackingInt(-32603);
    /// Error code indicating that a server received a notification or
    /// request before the server has received the `initialize` request.
    pub const server_not_initialized: Code = @fromBackingInt(-32002);
    pub const unknown_error_code: Code = @fromBackingInt(-32001);
};

pub const LspErrorCodes = struct {
    /// A request failed but it was syntactically correct, e.g the
    /// method name was known and the parameters were valid. The error
    /// message should contain human readable information about why
    /// the request failed.
    pub const request_failed: Code = @fromBackingInt(-32803);
    /// The server cancelled the request. This error code should
    /// only be used for requests that explicitly support being
    /// server cancellable.
    pub const server_cancelled: Code = @fromBackingInt(-32802);
    /// The server detected that the content of a document got
    /// modified outside normal conditions. A server should
    /// NOT send this error code if it detects a content change
    /// in it unprocessed messages. The result even computed
    /// on an older state might still be useful for the client.
    ///
    /// If a client decides that a result is not of any use anymore
    /// the client should cancel the request.
    pub const content_modified: Code = @fromBackingInt(-32801);
    /// The client has canceled a request and a server has detected
    /// the cancel.
    pub const request_cancelled: Code = @fromBackingInt(-32800);
};

/// A set of predefined range kinds.
pub const FoldingRangeKind = union(enum) {
    /// Folding range for a comment
    comment,
    /// Folding range for an import or include
    imports,
    /// Folding range for a region (e.g. `#region`)
    region,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(FoldingRangeKind, &.{
        "comment",
        "imports",
        "region",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A symbol kind.
pub const SymbolKind = enum(u32) {
    file = 1,
    module = 2,
    namespace = 3,
    package = 4,
    class = 5,
    method = 6,
    property = 7,
    field = 8,
    constructor = 9,
    @"enum" = 10,
    interface = 11,
    function = 12,
    variable = 13,
    constant = 14,
    string = 15,
    number = 16,
    boolean = 17,
    array = 18,
    object = 19,
    key = 20,
    null = 21,
    enum_member = 22,
    @"struct" = 23,
    event = 24,
    operator = 25,
    type_parameter = 26,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Symbol tags are extra annotations that tweak the rendering of a symbol.
pub const SymbolTag = enum(u32) {
    /// Render a symbol as obsolete, usually using a strike-out.
    deprecated = 1,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Moniker uniqueness level to define scope of the moniker.
pub const UniquenessLevel = union(enum) {
    /// The moniker is only unique inside a document
    document,
    /// The moniker is unique inside a project for which a dump got created
    project,
    /// The moniker is unique inside the group to which a project belongs
    group,
    /// The moniker is unique inside the moniker scheme.
    scheme,
    /// The moniker is globally unique
    global,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(UniquenessLevel, &.{
        "document",
        "project",
        "group",
        "scheme",
        "global",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The moniker kind.
pub const MonikerKind = union(enum) {
    /// The moniker represent a symbol that is imported into a project
    import,
    /// The moniker represents a symbol that is exported from a project
    @"export",
    /// The moniker represents a symbol that is local to a project (e.g. a local
    /// variable of a function, a class not visible outside the project, ...)
    local,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(MonikerKind, &.{
        "import",
        "export",
        "local",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Inlay hint kinds.
pub const InlayHintKind = enum(u32) {
    /// An inlay hint that for a type annotation.
    type = 1,
    /// An inlay hint that is for a parameter.
    parameter = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The message type
pub const MessageType = enum(u32) {
    /// An error message.
    @"error" = 1,
    /// A warning message.
    warning = 2,
    /// An information message.
    info = 3,
    /// A log message.
    log = 4,
    /// A debug message.
    debug = 5,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines how the host (editor) should sync
/// document changes to the language server.
pub const TextDocumentSyncKind = enum(u32) {
    /// Documents should not be synced at all.
    none = 0,
    /// Documents are synced by always sending the full content
    /// of the document.
    full = 1,
    /// Documents are synced by sending the full content on open.
    /// After that only incremental updates to the document are
    /// send.
    incremental = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Represents reasons why a text document is saved.
pub const TextDocumentSaveReason = enum(u32) {
    /// Manually triggered, e.g. by the user pressing save, by starting debugging,
    /// or by an API call.
    manual = 1,
    /// Automatic after a delay.
    after_delay = 2,
    /// When the editor lost focus.
    focus_out = 3,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The kind of a completion entry.
pub const CompletionItemKind = enum(u32) {
    text = 1,
    method = 2,
    function = 3,
    constructor = 4,
    field = 5,
    variable = 6,
    class = 7,
    interface = 8,
    module = 9,
    property = 10,
    unit = 11,
    value = 12,
    @"enum" = 13,
    keyword = 14,
    snippet = 15,
    color = 16,
    file = 17,
    reference = 18,
    folder = 19,
    enum_member = 20,
    constant = 21,
    @"struct" = 22,
    event = 23,
    operator = 24,
    type_parameter = 25,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Completion item tags are extra annotations that tweak the rendering of a completion
/// item.
pub const CompletionItemTag = enum(u32) {
    /// Render a completion as obsolete, usually using a strike-out.
    deprecated = 1,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines whether the insert text in a completion item should be interpreted as
/// plain text or a snippet.
pub const InsertTextFormat = enum(u32) {
    /// The primary text to be inserted is treated as a plain string.
    plain_text = 1,
    /// The primary text to be inserted is treated as a snippet.
    ///
    /// A snippet can define tab stops and placeholders with `$1`, `$2`
    /// and `${3:foo}`. `$0` defines the final tab stop, it defaults to
    /// the end of the snippet. Placeholders with equal identifiers are linked,
    /// that is typing in one will update others too.
    ///
    /// See also: https://microsoft.github.io/language-server-protocol/specifications/specification-current/#snippet_syntax
    snippet = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// How whitespace and indentation is handled during completion
/// item insertion.
pub const InsertTextMode = enum(u32) {
    /// The insertion or replace strings is taken as it is. If the
    /// value is multi line the lines below the cursor will be
    /// inserted using the indentation defined in the string value.
    /// The client will not apply any kind of adjustments to the
    /// string.
    as_is = 1,
    /// The editor adjusts leading whitespace of new lines so that
    /// they match the indentation up to the cursor of the line for
    /// which the item is accepted.
    ///
    /// Consider a line like this: <2tabs><cursor><3tabs>foo. Accepting a
    /// multi line completion item is indented using 2 tabs and all
    /// following lines inserted will be indented using 2 tabs as well.
    adjust_indentation = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A document highlight kind.
pub const DocumentHighlightKind = enum(u32) {
    /// A textual occurrence.
    text = 1,
    /// Read-access of a symbol, like reading a variable.
    read = 2,
    /// Write-access of a symbol, like writing to a variable.
    write = 3,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A set of predefined code action kinds
pub const CodeActionKind = union(enum) {
    /// Empty kind.
    empty,
    /// Base kind for quickfix actions: 'quickfix'
    quickfix,
    /// Base kind for refactoring actions: 'refactor'
    refactor,
    /// Base kind for refactoring extraction actions: 'refactor.extract'
    ///
    /// Example extract actions:
    ///
    /// - Extract method
    /// - Extract function
    /// - Extract variable
    /// - Extract interface from class
    /// - ...
    refactor_extract,
    /// Base kind for refactoring inline actions: 'refactor.inline'
    ///
    /// Example inline actions:
    ///
    /// - Inline function
    /// - Inline variable
    /// - Inline constant
    /// - ...
    refactor_inline,
    /// Base kind for refactoring move actions: `refactor.move`
    ///
    /// Example move actions:
    ///
    /// - Move a function to a new file
    /// - Move a property between classes
    /// - Move method to base class
    /// - ...
    refactor_move,
    /// Base kind for refactoring rewrite actions: 'refactor.rewrite'
    ///
    /// Example rewrite actions:
    ///
    /// - Convert JavaScript function to class
    /// - Add or remove parameter
    /// - Encapsulate field
    /// - Make method static
    /// - Move method to base class
    /// - ...
    refactor_rewrite,
    /// Base kind for source actions: `source`
    ///
    /// Source code actions apply to the entire file.
    source,
    /// Base kind for an organize imports source action: `source.organizeImports`
    source_organize_imports,
    /// Base kind for auto-fix source actions: `source.fixAll`.
    ///
    /// Fix all actions automatically fix errors that have a clear fix that do not require user input.
    /// They should not suppress errors or perform unsafe fixes such as generating new types or classes.
    source_fix_all,
    /// Base kind for all code actions applying to the entire notebook's scope. CodeActionKinds using
    /// this should always begin with `notebook.`
    notebook,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(CodeActionKind, &.{
        "",
        "quickfix",
        "refactor",
        "refactor.extract",
        "refactor.inline",
        "refactor.move",
        "refactor.rewrite",
        "source",
        "source.organizeImports",
        "source.fixAll",
        "notebook",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Code action tags are extra annotations that tweak the behavior of a code action.
pub const CodeActionTag = enum(u32) {
    /// Marks the code action as LLM-generated.
    llm_generated = 1,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TraceValue = union(enum) {
    /// Turn tracing off.
    off,
    /// Trace messages only.
    messages,
    /// Verbose message tracing.
    verbose,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(TraceValue, &.{
        "off",
        "messages",
        "verbose",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describes the content type that a client supports in various
/// result literals like `Hover`, `ParameterInfo` or `CompletionItem`.
///
/// Please note that `MarkupKinds` must not start with a `$`. This kinds
/// are reserved for internal usage.
pub const MarkupKind = union(enum) {
    /// Plain text is supported as a content format
    plaintext,
    /// Markdown is supported as a content format
    markdown,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(MarkupKind, &.{
        "plaintext",
        "markdown",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Predefined Language kinds
pub const LanguageKind = union(enum) {
    abap,
    bat,
    bibtex,
    clojure,
    coffeescript,
    c,
    cpp,
    csharp,
    css,
    d,
    pascal,
    diff,
    dart,
    dockerfile,
    elixir,
    erlang,
    fsharp,
    git_commit,
    git_rebase,
    go,
    groovy,
    handlebars,
    haskell,
    html,
    ini,
    java,
    javascript,
    javascriptreact,
    json,
    latex,
    less,
    lua,
    makefile,
    markdown,
    objective_c,
    objective_cpp,
    perl,
    perl6,
    php,
    plaintext,
    powershell,
    jade,
    python,
    r,
    razor,
    ruby,
    rust,
    scss,
    sass,
    scala,
    shaderlab,
    shellscript,
    sql,
    swift,
    typescript,
    typescriptreact,
    tex,
    vb,
    xml,
    xsl,
    yaml,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(LanguageKind, &.{
        "abap",
        "bat",
        "bibtex",
        "clojure",
        "coffeescript",
        "c",
        "cpp",
        "csharp",
        "css",
        "d",
        "pascal",
        "diff",
        "dart",
        "dockerfile",
        "elixir",
        "erlang",
        "fsharp",
        "git-commit",
        "git-rebase",
        "go",
        "groovy",
        "handlebars",
        "haskell",
        "html",
        "ini",
        "java",
        "javascript",
        "javascriptreact",
        "json",
        "latex",
        "less",
        "lua",
        "makefile",
        "markdown",
        "objective-c",
        "objective-cpp",
        "perl",
        "perl6",
        "php",
        "plaintext",
        "powershell",
        "jade",
        "python",
        "r",
        "razor",
        "ruby",
        "rust",
        "scss",
        "sass",
        "scala",
        "shaderlab",
        "shellscript",
        "sql",
        "swift",
        "typescript",
        "typescriptreact",
        "tex",
        "vb",
        "xml",
        "xsl",
        "yaml",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Describes how an inline completion provider was triggered.
pub const InlineCompletionTriggerKind = enum(u32) {
    /// Completion was triggered explicitly by a user gesture.
    invoked = 1,
    /// Completion was triggered automatically while editing.
    automatic = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A set of predefined position encoding kinds.
pub const PositionEncodingKind = union(enum) {
    /// Character offsets count UTF-8 code units (e.g. bytes).
    utf_8,
    /// Character offsets count UTF-16 code units.
    ///
    /// This is the default and must always be supported
    /// by servers
    utf_16,
    /// Character offsets count UTF-32 code units.
    ///
    /// Implementation note: these are the same as Unicode codepoints,
    /// so this `PositionEncodingKind` may also be used for an
    /// encoding-agnostic representation of character offsets.
    utf_32,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(PositionEncodingKind, &.{
        "utf-8",
        "utf-16",
        "utf-32",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The file event type
pub const FileChangeType = enum(u32) {
    /// The file got created.
    created = 1,
    /// The file got changed.
    changed = 2,
    /// The file got deleted.
    deleted = 3,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WatchKind = enum(u32) {
    /// Interested in create events.
    create = 1,
    /// Interested in change events
    change = 2,
    /// Interested in delete events
    delete = 4,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The diagnostic's severity.
pub const DiagnosticSeverity = enum(u32) {
    /// Reports an error.
    @"error" = 1,
    /// Reports a warning.
    warning = 2,
    /// Reports an information.
    information = 3,
    /// Reports a hint.
    hint = 4,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The diagnostic tags.
pub const DiagnosticTag = enum(u32) {
    /// Unused or unnecessary code.
    ///
    /// Clients are allowed to render diagnostics with this tag faded out instead of having
    /// an error squiggle.
    unnecessary = 1,
    /// Deprecated or obsolete code.
    ///
    /// Clients are allowed to rendered diagnostics with this tag strike through.
    deprecated = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// How a completion was triggered
pub const CompletionTriggerKind = enum(u32) {
    /// Completion was triggered by typing an identifier (24x7 code
    /// complete), manual invocation (e.g Ctrl+Space) or via API.
    invoked = 1,
    /// Completion was triggered by a trigger character specified by
    /// the `triggerCharacters` properties of the `CompletionRegistrationOptions`.
    trigger_character = 2,
    /// Completion was re-triggered as current completion list is incomplete
    trigger_for_incomplete_completions = 3,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Defines how values from a set of defaults and an individual item will be
/// merged.
pub const ApplyKind = enum(u32) {
    /// The value from the individual item (if provided and not `null`) will be
    /// used instead of the default.
    replace = 1,
    /// The value from the item will be merged with the default.
    ///
    /// The specific rules for mergeing values are defined against each field
    /// that supports merging.
    merge = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// How a signature help was triggered.
pub const SignatureHelpTriggerKind = enum(u32) {
    /// Signature help was invoked manually by the user or by a command.
    invoked = 1,
    /// Signature help was triggered by a trigger character.
    trigger_character = 2,
    /// Signature help was triggered by the cursor moving or by the document content changing.
    content_change = 3,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The reason why code actions were requested.
pub const CodeActionTriggerKind = enum(u32) {
    /// Code actions were explicitly requested by the user or by an extension.
    invoked = 1,
    /// Code actions were requested automatically.
    ///
    /// This typically happens when current selection in a file changes, but can
    /// also be triggered when file content changes.
    automatic = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A pattern kind describing if a glob pattern matches a file a folder or
/// both.
pub const FileOperationPatternKind = union(enum) {
    /// The pattern matches a file only.
    file,
    /// The pattern matches a folder only.
    folder,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(FileOperationPatternKind, &.{
        "file",
        "folder",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A notebook cell kind.
pub const NotebookCellKind = enum(u32) {
    /// A markup-cell is formatted source that is used for display.
    markup = 1,
    /// A code-cell is source code.
    code = 2,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ResourceOperationKind = union(enum) {
    /// Supports creating new files and folders.
    create,
    /// Supports renaming existing files and folders.
    rename,
    /// Supports deleting existing files and folders.
    delete,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(ResourceOperationKind, &.{
        "create",
        "rename",
        "delete",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const FailureHandlingKind = union(enum) {
    /// Applying the workspace change is simply aborted if one of the changes provided
    /// fails. All operations executed before the failing operation stay executed.
    abort,
    /// All operations are executed transactional. That means they either all
    /// succeed or no changes at all are applied to the workspace.
    transactional,
    /// If the workspace edit contains only textual file changes they are executed transactional.
    /// If resource changes (create, rename or delete file) are part of the change the failure
    /// handling strategy is abort.
    text_only_transactional,
    /// The client tries to undo the operations already executed. But there is no
    /// guarantee that this is succeeding.
    undo,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(FailureHandlingKind, &.{
        "abort",
        "transactional",
        "textOnlyTransactional",
        "undo",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const PrepareSupportDefaultBehavior = enum(u32) {
    /// The client's default behavior is to select the identifier
    /// according the to language's syntax rule.
    identifier = 1,
    _,

    pub const strand_form: described.Form = .number;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TokenFormat = union(enum) {
    relative,
    /// One this version does not name, as it came.
    other: []const u8,

    const spelled = fields.Words(TokenFormat, &.{
        "relative",
    });
    /// The arm `word` is.
    pub const of = spelled.of;
    /// The word as the wire has it.
    pub const text = spelled.text;
    pub const strand_form: described.Form = .words;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

// The messages.
/// A request to resolve the implementation locations of a symbol at a given text
/// document position. The request's parameter is of type TextDocumentPositionParams
/// the response is of type Definition or a Thenable that resolves to such.
pub const ImplementationRequest = struct {
    pub const method = "textDocument/implementation";
    pub const direction: Direction = .client_to_server;
    pub const Params = ImplementationParams;
    pub const Result = ?ImplementationRequestResult;
    pub const PartialResult = ImplementationRequestPartialResult;
    pub const RegistrationOptions = ImplementationRegistrationOptions;
};

pub const ImplementationRequestPartialResult = union(enum) {
    location_array: []const Location,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const ImplementationRequestResult = union(enum) {
    definition: Definition,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A request to resolve the type definition locations of a symbol at a given text
/// document position. The request's parameter is of type TextDocumentPositionParams
/// the response is of type Definition or a Thenable that resolves to such.
pub const TypeDefinitionRequest = struct {
    pub const method = "textDocument/typeDefinition";
    pub const direction: Direction = .client_to_server;
    pub const Params = TypeDefinitionParams;
    pub const Result = ?TypeDefinitionRequestResult;
    pub const PartialResult = TypeDefinitionRequestPartialResult;
    pub const RegistrationOptions = TypeDefinitionRegistrationOptions;
};

pub const TypeDefinitionRequestPartialResult = union(enum) {
    location_array: []const Location,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const TypeDefinitionRequestResult = union(enum) {
    definition: Definition,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The `workspace/workspaceFolders` is sent from the server to the client to fetch the open workspace folders.
pub const WorkspaceFoldersRequest = struct {
    pub const method = "workspace/workspaceFolders";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = ?[]const WorkspaceFolder;
};

/// The 'workspace/configuration' request is sent from the server to the client to fetch a certain
/// configuration setting.
///
/// This pull model replaces the old push model were the client signaled configuration change via an
/// event. If the server still needs to react to configuration changes (since the server caches the
/// result of `workspace/configuration` requests) the server should register for an empty configuration
/// change event and empty the cache if such an event is received.
pub const ConfigurationRequest = struct {
    pub const method = "workspace/configuration";
    pub const direction: Direction = .server_to_client;
    pub const Params = ConfigurationParams;
    pub const Result = []const LspAny;
};

/// A request to list all color symbols found in a given text document. The request's
/// parameter is of type DocumentColorParams the
/// response is of type ColorInformation[] or a Thenable
/// that resolves to such.
pub const DocumentColorRequest = struct {
    pub const method = "textDocument/documentColor";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentColorParams;
    pub const Result = []const ColorInformation;
    pub const PartialResult = []const ColorInformation;
    pub const RegistrationOptions = DocumentColorRegistrationOptions;
};

/// A request to list all presentation for a color. The request's
/// parameter is of type ColorPresentationParams the
/// response is of type ColorPresentation[] or a Thenable
/// that resolves to such.
pub const ColorPresentationRequest = struct {
    pub const method = "textDocument/colorPresentation";
    pub const direction: Direction = .client_to_server;
    pub const Params = ColorPresentationParams;
    pub const Result = []const ColorPresentation;
    pub const PartialResult = []const ColorPresentation;
    pub const RegistrationOptions = DocumentColorRegistrationOptions;
};

/// A request to provide folding ranges in a document. The request's
/// parameter is of type FoldingRangeParams, the
/// response is of type FoldingRangeList or a Thenable
/// that resolves to such.
pub const FoldingRangeRequest = struct {
    pub const method = "textDocument/foldingRange";
    pub const direction: Direction = .client_to_server;
    pub const Params = FoldingRangeParams;
    pub const Result = ?[]const FoldingRange;
    pub const PartialResult = []const FoldingRange;
    pub const RegistrationOptions = FoldingRangeRegistrationOptions;
};

/// A request to refresh the folding ranges in a document.
pub const FoldingRangeRefreshRequest = struct {
    pub const method = "workspace/foldingRange/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// A request to resolve the type definition locations of a symbol at a given text
/// document position. The request's parameter is of type TextDocumentPositionParams
/// the response is of type Declaration or a typed array of DeclarationLink
/// or a Thenable that resolves to such.
pub const DeclarationRequest = struct {
    pub const method = "textDocument/declaration";
    pub const direction: Direction = .client_to_server;
    pub const Params = DeclarationParams;
    pub const Result = ?DeclarationRequestResult;
    pub const PartialResult = DeclarationRequestPartialResult;
    pub const RegistrationOptions = DeclarationRegistrationOptions;
};

pub const DeclarationRequestPartialResult = union(enum) {
    location_array: []const Location,
    declaration_link_array: []const DeclarationLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DeclarationRequestResult = union(enum) {
    declaration: Declaration,
    declaration_link_array: []const DeclarationLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A request to provide selection ranges in a document. The request's
/// parameter is of type SelectionRangeParams, the
/// response is of type SelectionRange[] or a Thenable
/// that resolves to such.
pub const SelectionRangeRequest = struct {
    pub const method = "textDocument/selectionRange";
    pub const direction: Direction = .client_to_server;
    pub const Params = SelectionRangeParams;
    pub const Result = ?[]const SelectionRange;
    pub const PartialResult = []const SelectionRange;
    pub const RegistrationOptions = SelectionRangeRegistrationOptions;
};

/// The `window/workDoneProgress/create` request is sent from the server to the client to initiate progress
/// reporting from the server.
pub const WorkDoneProgressCreateRequest = struct {
    pub const method = "window/workDoneProgress/create";
    pub const direction: Direction = .server_to_client;
    pub const Params = WorkDoneProgressCreateParams;
    pub const Result = void;
};

/// A request to result a `CallHierarchyItem` in a document at a given position.
/// Can be used as an input to an incoming or outgoing call hierarchy.
pub const CallHierarchyPrepareRequest = struct {
    pub const method = "textDocument/prepareCallHierarchy";
    pub const direction: Direction = .client_to_server;
    pub const Params = CallHierarchyPrepareParams;
    pub const Result = ?[]const CallHierarchyItem;
    pub const RegistrationOptions = CallHierarchyRegistrationOptions;
};

/// A request to resolve the incoming calls for a given `CallHierarchyItem`.
pub const CallHierarchyIncomingCallsRequest = struct {
    pub const method = "callHierarchy/incomingCalls";
    pub const direction: Direction = .client_to_server;
    pub const Params = CallHierarchyIncomingCallsParams;
    pub const Result = ?[]const CallHierarchyIncomingCall;
    pub const PartialResult = []const CallHierarchyIncomingCall;
};

/// A request to resolve the outgoing calls for a given `CallHierarchyItem`.
pub const CallHierarchyOutgoingCallsRequest = struct {
    pub const method = "callHierarchy/outgoingCalls";
    pub const direction: Direction = .client_to_server;
    pub const Params = CallHierarchyOutgoingCallsParams;
    pub const Result = ?[]const CallHierarchyOutgoingCall;
    pub const PartialResult = []const CallHierarchyOutgoingCall;
};

pub const SemanticTokensRequest = struct {
    pub const method = "textDocument/semanticTokens/full";
    pub const direction: Direction = .client_to_server;
    pub const Params = SemanticTokensParams;
    pub const Result = ?SemanticTokens;
    pub const PartialResult = SemanticTokensPartialResult;
    pub const RegistrationOptions = SemanticTokensRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "textDocument/semanticTokens";
};

pub const SemanticTokensDeltaRequest = struct {
    pub const method = "textDocument/semanticTokens/full/delta";
    pub const direction: Direction = .client_to_server;
    pub const Params = SemanticTokensDeltaParams;
    pub const Result = ?SemanticTokensDeltaRequestResult;
    pub const PartialResult = SemanticTokensDeltaRequestPartialResult;
    pub const RegistrationOptions = SemanticTokensRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "textDocument/semanticTokens";
};

pub const SemanticTokensDeltaRequestPartialResult = union(enum) {
    semantic_tokens_partial_result: SemanticTokensPartialResult,
    semantic_tokens_delta_partial_result: SemanticTokensDeltaPartialResult,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensDeltaRequestResult = union(enum) {
    semantic_tokens: SemanticTokens,
    semantic_tokens_delta: SemanticTokensDelta,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const SemanticTokensRangeRequest = struct {
    pub const method = "textDocument/semanticTokens/range";
    pub const direction: Direction = .client_to_server;
    pub const Params = SemanticTokensRangeParams;
    pub const Result = ?SemanticTokens;
    pub const PartialResult = SemanticTokensPartialResult;
    /// The method it is registered under.
    pub const registration_method = "textDocument/semanticTokens";
};

pub const SemanticTokensRefreshRequest = struct {
    pub const method = "workspace/semanticTokens/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// A request to show a document. This request might open an
/// external program depending on the value of the URI to open.
/// For example a request to open `https://code.visualstudio.com/`
/// will very likely open the URI in a WEB browser.
pub const ShowDocumentRequest = struct {
    pub const method = "window/showDocument";
    pub const direction: Direction = .server_to_client;
    pub const Params = ShowDocumentParams;
    pub const Result = ShowDocumentResult;
};

/// A request to provide ranges that can be edited together.
pub const LinkedEditingRangeRequest = struct {
    pub const method = "textDocument/linkedEditingRange";
    pub const direction: Direction = .client_to_server;
    pub const Params = LinkedEditingRangeParams;
    pub const Result = ?LinkedEditingRanges;
    pub const RegistrationOptions = LinkedEditingRangeRegistrationOptions;
};

/// The will create files request is sent from the client to the server before files are actually
/// created as long as the creation is triggered from within the client.
///
/// The request can return a `WorkspaceEdit` which will be applied to workspace before the
/// files are created. Hence the `WorkspaceEdit` can not manipulate the content of the file
/// to be created.
pub const WillCreateFilesRequest = struct {
    pub const method = "workspace/willCreateFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = CreateFilesParams;
    pub const Result = ?WorkspaceEdit;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// The will rename files request is sent from the client to the server before files are actually
/// renamed as long as the rename is triggered from within the client.
pub const WillRenameFilesRequest = struct {
    pub const method = "workspace/willRenameFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = RenameFilesParams;
    pub const Result = ?WorkspaceEdit;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// The did delete files notification is sent from the client to the server when
/// files were deleted from within the client.
pub const WillDeleteFilesRequest = struct {
    pub const method = "workspace/willDeleteFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = DeleteFilesParams;
    pub const Result = ?WorkspaceEdit;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// A request to get the moniker of a symbol at a given text document position.
/// The request parameter is of type TextDocumentPositionParams.
/// The response is of type Moniker[] or `null`.
pub const MonikerRequest = struct {
    pub const method = "textDocument/moniker";
    pub const direction: Direction = .client_to_server;
    pub const Params = MonikerParams;
    pub const Result = ?[]const Moniker;
    pub const PartialResult = []const Moniker;
    pub const RegistrationOptions = MonikerRegistrationOptions;
};

/// A request to result a `TypeHierarchyItem` in a document at a given position.
/// Can be used as an input to a subtypes or supertypes type hierarchy.
pub const TypeHierarchyPrepareRequest = struct {
    pub const method = "textDocument/prepareTypeHierarchy";
    pub const direction: Direction = .client_to_server;
    pub const Params = TypeHierarchyPrepareParams;
    pub const Result = ?[]const TypeHierarchyItem;
    pub const RegistrationOptions = TypeHierarchyRegistrationOptions;
};

/// A request to resolve the supertypes for a given `TypeHierarchyItem`.
pub const TypeHierarchySupertypesRequest = struct {
    pub const method = "typeHierarchy/supertypes";
    pub const direction: Direction = .client_to_server;
    pub const Params = TypeHierarchySupertypesParams;
    pub const Result = ?[]const TypeHierarchyItem;
    pub const PartialResult = []const TypeHierarchyItem;
};

/// A request to resolve the subtypes for a given `TypeHierarchyItem`.
pub const TypeHierarchySubtypesRequest = struct {
    pub const method = "typeHierarchy/subtypes";
    pub const direction: Direction = .client_to_server;
    pub const Params = TypeHierarchySubtypesParams;
    pub const Result = ?[]const TypeHierarchyItem;
    pub const PartialResult = []const TypeHierarchyItem;
};

/// A request to provide inline values in a document. The request's parameter is of
/// type InlineValueParams, the response is of type
/// InlineValue[] or a Thenable that resolves to such.
pub const InlineValueRequest = struct {
    pub const method = "textDocument/inlineValue";
    pub const direction: Direction = .client_to_server;
    pub const Params = InlineValueParams;
    pub const Result = ?[]const InlineValue;
    pub const PartialResult = []const InlineValue;
    pub const RegistrationOptions = InlineValueRegistrationOptions;
};

pub const InlineValueRefreshRequest = struct {
    pub const method = "workspace/inlineValue/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// A request to provide inlay hints in a document. The request's parameter is of
/// type InlayHintsParams, the response is of type
/// InlayHint[] or a Thenable that resolves to such.
pub const InlayHintRequest = struct {
    pub const method = "textDocument/inlayHint";
    pub const direction: Direction = .client_to_server;
    pub const Params = InlayHintParams;
    pub const Result = ?[]const InlayHint;
    pub const PartialResult = []const InlayHint;
    pub const RegistrationOptions = InlayHintRegistrationOptions;
};

/// A request to resolve additional properties for an inlay hint.
/// The request's parameter is of type InlayHint, the response is
/// of type InlayHint or a Thenable that resolves to such.
pub const InlayHintResolveRequest = struct {
    pub const method = "inlayHint/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = InlayHint;
    pub const Result = InlayHint;
};

pub const InlayHintRefreshRequest = struct {
    pub const method = "workspace/inlayHint/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// The document diagnostic request definition.
pub const DocumentDiagnosticRequest = struct {
    pub const method = "textDocument/diagnostic";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentDiagnosticParams;
    pub const Result = DocumentDiagnosticReport;
    pub const PartialResult = DocumentDiagnosticReportProgress;
    pub const ErrorData = DiagnosticServerCancellationData;
    pub const RegistrationOptions = DiagnosticRegistrationOptions;
};

/// The workspace diagnostic request definition.
pub const WorkspaceDiagnosticRequest = struct {
    pub const method = "workspace/diagnostic";
    pub const direction: Direction = .client_to_server;
    pub const Params = WorkspaceDiagnosticParams;
    pub const Result = WorkspaceDiagnosticReport;
    pub const PartialResult = WorkspaceDiagnosticReportPartialResult;
    pub const ErrorData = DiagnosticServerCancellationData;
};

/// The diagnostic refresh request definition.
pub const DiagnosticRefreshRequest = struct {
    pub const method = "workspace/diagnostic/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// A request to provide inline completions in a document. The request's parameter is of
/// type InlineCompletionParams, the response is of type
/// InlineCompletion[] or a Thenable that resolves to such.
pub const InlineCompletionRequest = struct {
    pub const method = "textDocument/inlineCompletion";
    pub const direction: Direction = .client_to_server;
    pub const Params = InlineCompletionParams;
    pub const Result = ?InlineCompletionRequestResult;
    pub const PartialResult = []const InlineCompletionItem;
    pub const RegistrationOptions = InlineCompletionRegistrationOptions;
};

pub const InlineCompletionRequestResult = union(enum) {
    inline_completion_list: InlineCompletionList,
    inline_completion_item_array: []const InlineCompletionItem,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// The `workspace/textDocumentContent` request is sent from the client to the
/// server to request the content of a text document.
pub const TextDocumentContentRequest = struct {
    pub const method = "workspace/textDocumentContent";
    pub const direction: Direction = .client_to_server;
    pub const Params = TextDocumentContentParams;
    pub const Result = TextDocumentContentResult;
    pub const RegistrationOptions = TextDocumentContentRegistrationOptions;
};

/// The `workspace/textDocumentContent` request is sent from the server to the client to refresh
/// the content of a specific text document.
pub const TextDocumentContentRefreshRequest = struct {
    pub const method = "workspace/textDocumentContent/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = TextDocumentContentRefreshParams;
    pub const Result = void;
};

/// The `client/registerCapability` request is sent from the server to the client to register a new capability
/// handler on the client side.
pub const RegistrationRequest = struct {
    pub const method = "client/registerCapability";
    pub const direction: Direction = .server_to_client;
    pub const Params = RegistrationParams;
    pub const Result = void;
};

/// The `client/unregisterCapability` request is sent from the server to the client to unregister a previously registered capability
/// handler on the client side.
pub const UnregistrationRequest = struct {
    pub const method = "client/unregisterCapability";
    pub const direction: Direction = .server_to_client;
    pub const Params = UnregistrationParams;
    pub const Result = void;
};

/// The initialize request is sent from the client to the server.
/// It is sent once as the request after starting up the server.
/// The requests parameter is of type InitializeParams
/// the response if of type InitializeResult of a Thenable that
/// resolves to such.
pub const InitializeRequest = struct {
    pub const method = "initialize";
    pub const direction: Direction = .client_to_server;
    pub const Params = InitializeParams;
    pub const Result = InitializeResult;
    pub const ErrorData = InitializeError;
};

/// A shutdown request is sent from the client to the server.
/// It is sent once when the client decides to shutdown the
/// server. The only notification that is sent after a shutdown request
/// is the exit event.
pub const ShutdownRequest = struct {
    pub const method = "shutdown";
    pub const direction: Direction = .client_to_server;
    pub const Params = void;
    pub const Result = void;
};

/// The show message request is sent from the server to the client to show a message
/// and a set of options actions to the user.
pub const ShowMessageRequest = struct {
    pub const method = "window/showMessageRequest";
    pub const direction: Direction = .server_to_client;
    pub const Params = ShowMessageRequestParams;
    pub const Result = ?MessageActionItem;
};

/// A document will save request is sent from the client to the server before
/// the document is actually saved. The request can return an array of TextEdits
/// which will be applied to the text document before it is saved. Please note that
/// clients might drop results if computing the text edits took too long or if a
/// server constantly fails on this request. This is done to keep the save fast and
/// reliable.
pub const WillSaveTextDocumentWaitUntilRequest = struct {
    pub const method = "textDocument/willSaveWaitUntil";
    pub const direction: Direction = .client_to_server;
    pub const Params = WillSaveTextDocumentParams;
    pub const Result = ?[]const TextEdit;
    pub const RegistrationOptions = TextDocumentRegistrationOptions;
};

/// Request to request completion at a given text document position. The request's
/// parameter is of type TextDocumentPosition the response
/// is of type CompletionItem[] or CompletionList
/// or a Thenable that resolves to such.
///
/// The request can delay the computation of the `detail`
/// and `documentation` properties to the `completionItem/resolve`
/// request. However, properties that are needed for the initial sorting and filtering, like `sortText`,
/// `filterText`, `insertText`, and `textEdit`, must not be changed during resolve.
pub const CompletionRequest = struct {
    pub const method = "textDocument/completion";
    pub const direction: Direction = .client_to_server;
    pub const Params = CompletionParams;
    pub const Result = ?CompletionRequestResult;
    pub const PartialResult = []const CompletionItem;
    pub const RegistrationOptions = CompletionRegistrationOptions;
};

pub const CompletionRequestResult = union(enum) {
    completion_item_array: []const CompletionItem,
    completion_list: CompletionList,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Request to resolve additional information for a given completion item.The request's
/// parameter is of type CompletionItem the response
/// is of type CompletionItem or a Thenable that resolves to such.
pub const CompletionResolveRequest = struct {
    pub const method = "completionItem/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = CompletionItem;
    pub const Result = CompletionItem;
};

/// Request to request hover information at a given text document position. The request's
/// parameter is of type TextDocumentPosition the response is of
/// type Hover or a Thenable that resolves to such.
pub const HoverRequest = struct {
    pub const method = "textDocument/hover";
    pub const direction: Direction = .client_to_server;
    pub const Params = HoverParams;
    pub const Result = ?Hover;
    pub const RegistrationOptions = HoverRegistrationOptions;
};

pub const SignatureHelpRequest = struct {
    pub const method = "textDocument/signatureHelp";
    pub const direction: Direction = .client_to_server;
    pub const Params = SignatureHelpParams;
    pub const Result = ?SignatureHelp;
    pub const RegistrationOptions = SignatureHelpRegistrationOptions;
};

/// A request to resolve the definition location of a symbol at a given text
/// document position. The request's parameter is of type TextDocumentPosition
/// the response is of either type Definition or a typed array of
/// DefinitionLink or a Thenable that resolves to such.
pub const DefinitionRequest = struct {
    pub const method = "textDocument/definition";
    pub const direction: Direction = .client_to_server;
    pub const Params = DefinitionParams;
    pub const Result = ?DefinitionRequestResult;
    pub const PartialResult = DefinitionRequestPartialResult;
    pub const RegistrationOptions = DefinitionRegistrationOptions;
};

pub const DefinitionRequestPartialResult = union(enum) {
    location_array: []const Location,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DefinitionRequestResult = union(enum) {
    definition: Definition,
    definition_link_array: []const DefinitionLink,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A request to resolve project-wide references for the symbol denoted
/// by the given text document position. The request's parameter is of
/// type ReferenceParams the response is of type
/// Location[] or a Thenable that resolves to such.
pub const ReferencesRequest = struct {
    pub const method = "textDocument/references";
    pub const direction: Direction = .client_to_server;
    pub const Params = ReferenceParams;
    pub const Result = ?[]const Location;
    pub const PartialResult = []const Location;
    pub const RegistrationOptions = ReferenceRegistrationOptions;
};

/// Request to resolve a DocumentHighlight for a given
/// text document position. The request's parameter is of type TextDocumentPosition
/// the request response is an array of type DocumentHighlight
/// or a Thenable that resolves to such.
pub const DocumentHighlightRequest = struct {
    pub const method = "textDocument/documentHighlight";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentHighlightParams;
    pub const Result = ?[]const DocumentHighlight;
    pub const PartialResult = []const DocumentHighlight;
    pub const RegistrationOptions = DocumentHighlightRegistrationOptions;
};

/// A request to list all symbols found in a given text document. The request's
/// parameter is of type TextDocumentIdentifier the
/// response is of type SymbolInformation[] or a Thenable
/// that resolves to such.
pub const DocumentSymbolRequest = struct {
    pub const method = "textDocument/documentSymbol";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentSymbolParams;
    pub const Result = ?DocumentSymbolRequestResult;
    pub const PartialResult = DocumentSymbolRequestPartialResult;
    pub const RegistrationOptions = DocumentSymbolRegistrationOptions;
};

pub const DocumentSymbolRequestPartialResult = union(enum) {
    symbol_information_array: []const SymbolInformation,
    document_symbol_array: []const DocumentSymbol,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const DocumentSymbolRequestResult = union(enum) {
    symbol_information_array: []const SymbolInformation,
    document_symbol_array: []const DocumentSymbol,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A request to provide commands for the given text document and range.
pub const CodeActionRequest = struct {
    pub const method = "textDocument/codeAction";
    pub const direction: Direction = .client_to_server;
    pub const Params = CodeActionParams;
    pub const Result = ?[]const CodeActionRequestResult;
    pub const PartialResult = []const CodeActionRequestPartialResult;
    pub const RegistrationOptions = CodeActionRegistrationOptions;
};

pub const CodeActionRequestPartialResult = union(enum) {
    command: Command,
    code_action: CodeAction,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const CodeActionRequestResult = union(enum) {
    command: Command,
    code_action: CodeAction,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// Request to resolve additional information for a given code action.The request's
/// parameter is of type CodeAction the response
/// is of type CodeAction or a Thenable that resolves to such.
pub const CodeActionResolveRequest = struct {
    pub const method = "codeAction/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = CodeAction;
    pub const Result = CodeAction;
};

/// A request to list project-wide symbols matching the query string given
/// by the WorkspaceSymbolParams. The response is
/// of type SymbolInformation[] or a Thenable that
/// resolves to such.
///
///  need to advertise support for WorkspaceSymbols via the client capability
///  `workspace.symbol.resolveSupport`.
pub const WorkspaceSymbolRequest = struct {
    pub const method = "workspace/symbol";
    pub const direction: Direction = .client_to_server;
    pub const Params = WorkspaceSymbolParams;
    pub const Result = ?WorkspaceSymbolRequestResult;
    pub const PartialResult = WorkspaceSymbolRequestPartialResult;
    pub const RegistrationOptions = WorkspaceSymbolRegistrationOptions;
};

pub const WorkspaceSymbolRequestPartialResult = union(enum) {
    workspace_symbol_array: []const WorkspaceSymbol,
    symbol_information_array: []const SymbolInformation,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

pub const WorkspaceSymbolRequestResult = union(enum) {
    workspace_symbol_array: []const WorkspaceSymbol,
    symbol_information_array: []const SymbolInformation,

    pub const strand = .{ .untagged = true };
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// A request to resolve the range inside the workspace
/// symbol's location.
pub const WorkspaceSymbolResolveRequest = struct {
    pub const method = "workspaceSymbol/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = WorkspaceSymbol;
    pub const Result = WorkspaceSymbol;
};

/// A request to provide code lens for the given text document.
pub const CodeLensRequest = struct {
    pub const method = "textDocument/codeLens";
    pub const direction: Direction = .client_to_server;
    pub const Params = CodeLensParams;
    pub const Result = ?[]const CodeLens;
    pub const PartialResult = []const CodeLens;
    pub const RegistrationOptions = CodeLensRegistrationOptions;
};

/// A request to resolve a command for a given code lens.
pub const CodeLensResolveRequest = struct {
    pub const method = "codeLens/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = CodeLens;
    pub const Result = CodeLens;
};

/// A request to refresh all code actions
pub const CodeLensRefreshRequest = struct {
    pub const method = "workspace/codeLens/refresh";
    pub const direction: Direction = .server_to_client;
    pub const Params = void;
    pub const Result = void;
};

/// A request to provide document links
pub const DocumentLinkRequest = struct {
    pub const method = "textDocument/documentLink";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentLinkParams;
    pub const Result = ?[]const DocumentLink;
    pub const PartialResult = []const DocumentLink;
    pub const RegistrationOptions = DocumentLinkRegistrationOptions;
};

/// Request to resolve additional information for a given document link. The request's
/// parameter is of type DocumentLink the response
/// is of type DocumentLink or a Thenable that resolves to such.
pub const DocumentLinkResolveRequest = struct {
    pub const method = "documentLink/resolve";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentLink;
    pub const Result = DocumentLink;
};

/// A request to format a whole document.
pub const DocumentFormattingRequest = struct {
    pub const method = "textDocument/formatting";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentFormattingParams;
    pub const Result = ?[]const TextEdit;
    pub const RegistrationOptions = DocumentFormattingRegistrationOptions;
};

/// A request to format a range in a document.
pub const DocumentRangeFormattingRequest = struct {
    pub const method = "textDocument/rangeFormatting";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentRangeFormattingParams;
    pub const Result = ?[]const TextEdit;
    pub const RegistrationOptions = DocumentRangeFormattingRegistrationOptions;
};

/// A request to format ranges in a document.
pub const DocumentRangesFormattingRequest = struct {
    pub const method = "textDocument/rangesFormatting";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentRangesFormattingParams;
    pub const Result = ?[]const TextEdit;
    pub const RegistrationOptions = DocumentRangeFormattingRegistrationOptions;
};

/// A request to format a document on type.
pub const DocumentOnTypeFormattingRequest = struct {
    pub const method = "textDocument/onTypeFormatting";
    pub const direction: Direction = .client_to_server;
    pub const Params = DocumentOnTypeFormattingParams;
    pub const Result = ?[]const TextEdit;
    pub const RegistrationOptions = DocumentOnTypeFormattingRegistrationOptions;
};

/// A request to rename a symbol.
pub const RenameRequest = struct {
    pub const method = "textDocument/rename";
    pub const direction: Direction = .client_to_server;
    pub const Params = RenameParams;
    pub const Result = ?WorkspaceEdit;
    pub const RegistrationOptions = RenameRegistrationOptions;
};

/// A request to test and perform the setup necessary for a rename.
pub const PrepareRenameRequest = struct {
    pub const method = "textDocument/prepareRename";
    pub const direction: Direction = .client_to_server;
    pub const Params = PrepareRenameParams;
    pub const Result = ?PrepareRenameResult;
};

/// A request send from the client to the server to execute a command. The request might return
/// a workspace edit which the client will apply to the workspace.
pub const ExecuteCommandRequest = struct {
    pub const method = "workspace/executeCommand";
    pub const direction: Direction = .client_to_server;
    pub const Params = ExecuteCommandParams;
    pub const Result = ?LspAny;
    pub const RegistrationOptions = ExecuteCommandRegistrationOptions;
};

/// A request sent from the server to the client to modified certain resources.
pub const ApplyWorkspaceEditRequest = struct {
    pub const method = "workspace/applyEdit";
    pub const direction: Direction = .server_to_client;
    pub const Params = ApplyWorkspaceEditParams;
    pub const Result = ApplyWorkspaceEditResult;
};

/// The `workspace/didChangeWorkspaceFolders` notification is sent from the client to the server when the workspace
/// folder configuration changes.
pub const DidChangeWorkspaceFoldersNotification = struct {
    pub const method = "workspace/didChangeWorkspaceFolders";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidChangeWorkspaceFoldersParams;
};

/// The `window/workDoneProgress/cancel` notification is sent from  the client to the server to cancel a progress
/// initiated on the server side.
pub const WorkDoneProgressCancelNotification = struct {
    pub const method = "window/workDoneProgress/cancel";
    pub const direction: Direction = .client_to_server;
    pub const Params = WorkDoneProgressCancelParams;
};

/// The did create files notification is sent from the client to the server when
/// files were created from within the client.
pub const DidCreateFilesNotification = struct {
    pub const method = "workspace/didCreateFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = CreateFilesParams;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// The did rename files notification is sent from the client to the server when
/// files were renamed from within the client.
pub const DidRenameFilesNotification = struct {
    pub const method = "workspace/didRenameFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = RenameFilesParams;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// The will delete files request is sent from the client to the server before files are actually
/// deleted as long as the deletion is triggered from within the client.
pub const DidDeleteFilesNotification = struct {
    pub const method = "workspace/didDeleteFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = DeleteFilesParams;
    pub const RegistrationOptions = FileOperationRegistrationOptions;
};

/// A notification sent when a notebook opens.
pub const DidOpenNotebookDocumentNotification = struct {
    pub const method = "notebookDocument/didOpen";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidOpenNotebookDocumentParams;
    pub const RegistrationOptions = NotebookDocumentSyncRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "notebookDocument/sync";
};

pub const DidChangeNotebookDocumentNotification = struct {
    pub const method = "notebookDocument/didChange";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidChangeNotebookDocumentParams;
    pub const RegistrationOptions = NotebookDocumentSyncRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "notebookDocument/sync";
};

/// A notification sent when a notebook document is saved.
pub const DidSaveNotebookDocumentNotification = struct {
    pub const method = "notebookDocument/didSave";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidSaveNotebookDocumentParams;
    pub const RegistrationOptions = NotebookDocumentSyncRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "notebookDocument/sync";
};

/// A notification sent when a notebook closes.
pub const DidCloseNotebookDocumentNotification = struct {
    pub const method = "notebookDocument/didClose";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidCloseNotebookDocumentParams;
    pub const RegistrationOptions = NotebookDocumentSyncRegistrationOptions;
    /// The method it is registered under.
    pub const registration_method = "notebookDocument/sync";
};

/// The initialized notification is sent from the client to the
/// server after the client is fully initialized and the server
/// is allowed to send requests from the server to the client.
pub const InitializedNotification = struct {
    pub const method = "initialized";
    pub const direction: Direction = .client_to_server;
    pub const Params = InitializedParams;
};

/// The exit event is sent from the client to the server to
/// ask the server to exit its process.
pub const ExitNotification = struct {
    pub const method = "exit";
    pub const direction: Direction = .client_to_server;
    pub const Params = void;
};

/// The configuration change notification is sent from the client to the server
/// when the client's configuration has changed. The notification contains
/// the changed configuration as defined by the language client.
pub const DidChangeConfigurationNotification = struct {
    pub const method = "workspace/didChangeConfiguration";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidChangeConfigurationParams;
    pub const RegistrationOptions = DidChangeConfigurationRegistrationOptions;
};

/// The show message notification is sent from a server to a client to ask
/// the client to display a particular message in the user interface.
pub const ShowMessageNotification = struct {
    pub const method = "window/showMessage";
    pub const direction: Direction = .server_to_client;
    pub const Params = ShowMessageParams;
};

/// The log message notification is sent from the server to the client to ask
/// the client to log a particular message.
pub const LogMessageNotification = struct {
    pub const method = "window/logMessage";
    pub const direction: Direction = .server_to_client;
    pub const Params = LogMessageParams;
};

/// The telemetry event notification is sent from the server to the client to ask
/// the client to log telemetry data.
pub const TelemetryEventNotification = struct {
    pub const method = "telemetry/event";
    pub const direction: Direction = .server_to_client;
    pub const Params = LspAny;
};

/// The document open notification is sent from the client to the server to signal
/// newly opened text documents. The document's truth is now managed by the client
/// and the server must not try to read the document's truth using the document's
/// uri. Open in this sense means it is managed by the client. It doesn't necessarily
/// mean that its content is presented in an editor. An open notification must not
/// be sent more than once without a corresponding close notification send before.
/// This means open and close notification must be balanced and the max open count
/// is one.
pub const DidOpenTextDocumentNotification = struct {
    pub const method = "textDocument/didOpen";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidOpenTextDocumentParams;
    pub const RegistrationOptions = TextDocumentRegistrationOptions;
};

/// The document change notification is sent from the client to the server to signal
/// changes to a text document.
pub const DidChangeTextDocumentNotification = struct {
    pub const method = "textDocument/didChange";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidChangeTextDocumentParams;
    pub const RegistrationOptions = TextDocumentChangeRegistrationOptions;
};

/// The document close notification is sent from the client to the server when
/// the document got closed in the client. The document's truth now exists where
/// the document's uri points to (e.g. if the document's uri is a file uri the
/// truth now exists on disk). As with the open notification the close notification
/// is about managing the document's content. Receiving a close notification
/// doesn't mean that the document was open in an editor before. A close
/// notification requires a previous open notification to be sent.
pub const DidCloseTextDocumentNotification = struct {
    pub const method = "textDocument/didClose";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidCloseTextDocumentParams;
    pub const RegistrationOptions = TextDocumentRegistrationOptions;
};

/// The document save notification is sent from the client to the server when
/// the document got saved in the client.
pub const DidSaveTextDocumentNotification = struct {
    pub const method = "textDocument/didSave";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidSaveTextDocumentParams;
    pub const RegistrationOptions = TextDocumentSaveRegistrationOptions;
};

/// A document will save notification is sent from the client to the server before
/// the document is actually saved.
pub const WillSaveTextDocumentNotification = struct {
    pub const method = "textDocument/willSave";
    pub const direction: Direction = .client_to_server;
    pub const Params = WillSaveTextDocumentParams;
    pub const RegistrationOptions = TextDocumentRegistrationOptions;
};

/// The watched files notification is sent from the client to the server when
/// the client detects changes to file watched by the language client.
pub const DidChangeWatchedFilesNotification = struct {
    pub const method = "workspace/didChangeWatchedFiles";
    pub const direction: Direction = .client_to_server;
    pub const Params = DidChangeWatchedFilesParams;
    pub const RegistrationOptions = DidChangeWatchedFilesRegistrationOptions;
};

/// Diagnostics notification are sent from the server to the client to signal
/// results of validation runs.
pub const PublishDiagnosticsNotification = struct {
    pub const method = "textDocument/publishDiagnostics";
    pub const direction: Direction = .server_to_client;
    pub const Params = PublishDiagnosticsParams;
};

pub const SetTraceNotification = struct {
    pub const method = "$/setTrace";
    pub const direction: Direction = .client_to_server;
    pub const Params = SetTraceParams;
};

pub const LogTraceNotification = struct {
    pub const method = "$/logTrace";
    pub const direction: Direction = .server_to_client;
    pub const Params = LogTraceParams;
};

pub const CancelNotification = struct {
    pub const method = "$/cancelRequest";
    pub const direction: Direction = .both;
    pub const Params = CancelParams;
};

pub const ProgressNotification = struct {
    pub const method = "$/progress";
    pub const direction: Direction = .both;
    pub const Params = ProgressParams;
};

/// Every request, for a program that goes over them.
pub const requests = .{
    ImplementationRequest,
    TypeDefinitionRequest,
    WorkspaceFoldersRequest,
    ConfigurationRequest,
    DocumentColorRequest,
    ColorPresentationRequest,
    FoldingRangeRequest,
    FoldingRangeRefreshRequest,
    DeclarationRequest,
    SelectionRangeRequest,
    WorkDoneProgressCreateRequest,
    CallHierarchyPrepareRequest,
    CallHierarchyIncomingCallsRequest,
    CallHierarchyOutgoingCallsRequest,
    SemanticTokensRequest,
    SemanticTokensDeltaRequest,
    SemanticTokensRangeRequest,
    SemanticTokensRefreshRequest,
    ShowDocumentRequest,
    LinkedEditingRangeRequest,
    WillCreateFilesRequest,
    WillRenameFilesRequest,
    WillDeleteFilesRequest,
    MonikerRequest,
    TypeHierarchyPrepareRequest,
    TypeHierarchySupertypesRequest,
    TypeHierarchySubtypesRequest,
    InlineValueRequest,
    InlineValueRefreshRequest,
    InlayHintRequest,
    InlayHintResolveRequest,
    InlayHintRefreshRequest,
    DocumentDiagnosticRequest,
    WorkspaceDiagnosticRequest,
    DiagnosticRefreshRequest,
    InlineCompletionRequest,
    TextDocumentContentRequest,
    TextDocumentContentRefreshRequest,
    RegistrationRequest,
    UnregistrationRequest,
    InitializeRequest,
    ShutdownRequest,
    ShowMessageRequest,
    WillSaveTextDocumentWaitUntilRequest,
    CompletionRequest,
    CompletionResolveRequest,
    HoverRequest,
    SignatureHelpRequest,
    DefinitionRequest,
    ReferencesRequest,
    DocumentHighlightRequest,
    DocumentSymbolRequest,
    CodeActionRequest,
    CodeActionResolveRequest,
    WorkspaceSymbolRequest,
    WorkspaceSymbolResolveRequest,
    CodeLensRequest,
    CodeLensResolveRequest,
    CodeLensRefreshRequest,
    DocumentLinkRequest,
    DocumentLinkResolveRequest,
    DocumentFormattingRequest,
    DocumentRangeFormattingRequest,
    DocumentRangesFormattingRequest,
    DocumentOnTypeFormattingRequest,
    RenameRequest,
    PrepareRenameRequest,
    ExecuteCommandRequest,
    ApplyWorkspaceEditRequest,
};

/// Every notification, for a program that goes over them.
pub const notifications = .{
    DidChangeWorkspaceFoldersNotification,
    WorkDoneProgressCancelNotification,
    DidCreateFilesNotification,
    DidRenameFilesNotification,
    DidDeleteFilesNotification,
    DidOpenNotebookDocumentNotification,
    DidChangeNotebookDocumentNotification,
    DidSaveNotebookDocumentNotification,
    DidCloseNotebookDocumentNotification,
    InitializedNotification,
    ExitNotification,
    DidChangeConfigurationNotification,
    ShowMessageNotification,
    LogMessageNotification,
    TelemetryEventNotification,
    DidOpenTextDocumentNotification,
    DidChangeTextDocumentNotification,
    DidCloseTextDocumentNotification,
    DidSaveTextDocumentNotification,
    WillSaveTextDocumentNotification,
    DidChangeWatchedFilesNotification,
    PublishDiagnosticsNotification,
    SetTraceNotification,
    LogTraceNotification,
    CancelNotification,
    ProgressNotification,
};
