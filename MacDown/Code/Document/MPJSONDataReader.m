//
//  MPJSONDataReader.m
//  MacDown
//

#import "MPJSONDataReader.h"

static const NSUInteger kMPJSONDefaultMaximumDepth = 512;


/// One parse over one string. Positions are UTF-16 code units, which is what
/// NSString and the editor count in, so a reported column lands where the
/// editor's caret would.
@interface MPJSONParse : NSObject
@property (nonatomic) NSUInteger maximumDepth;
@property (nonatomic, strong) NSError *error;
@end

@implementation MPJSONParse
{
    unichar *_chars;
    NSUInteger _length;
    NSUInteger _index;
    NSUInteger _line;        // 1-based
    NSUInteger _lineStart;   // index of the first character of _line
}

- (instancetype)initWithString:(NSString *)string
{
    self = [super init];
    if (!self)
        return nil;
    _length = string.length;
    _chars = malloc(sizeof(unichar) * (_length ? _length : 1));
    [string getCharacters:_chars range:NSMakeRange(0, _length)];
    _line = 1;
    _lineStart = 0;
    return self;
}

- (void)dealloc
{
    free(_chars);
}

#pragma mark - Failure

- (NSUInteger)column
{
    return _index - _lineStart + 1;
}

- (id)fail:(NSString *)message
{
    return [self failWithCode:MPDataReaderErrorSyntax message:message];
}

- (id)failWithCode:(MPDataReaderErrorCode)code message:(NSString *)message
{
    if (!self.error)
        self.error = MPDataReaderError(code, message, _line, self.column);
    return nil;
}

- (NSString *)describeCurrent
{
    if (_index >= _length)
        return NSLocalizedString(@"the end of the file",
                                 @"JSON error: what was found");
    unichar c = _chars[_index];
    if (c < 0x20)
        return [NSString stringWithFormat:@"U+%04X", c];
    return [NSString stringWithFormat:@"“%C”", c];
}

- (id)failExpecting:(NSString *)expected
{
    NSString *format = NSLocalizedString(@"Expected %@ but found %@.",
                                         @"JSON error: expected X, found Y");
    return [self fail:[NSString stringWithFormat:format, expected,
                       [self describeCurrent]]];
}

#pragma mark - Scanning

- (void)skipWhitespace
{
    while (_index < _length)
    {
        unichar c = _chars[_index];
        if (c == '\n')
        {
            _index++;
            _line++;
            _lineStart = _index;
        }
        else if (c == ' ' || c == '\t' || c == '\r')
        {
            _index++;
        }
        else
        {
            break;
        }
    }
}

- (BOOL)consumeLiteral:(NSString *)literal
{
    NSUInteger n = literal.length;
    if (_index + n > _length)
        return NO;
    for (NSUInteger i = 0; i < n; i++)
    {
        if (_chars[_index + i] != [literal characterAtIndex:i])
            return NO;
    }
    _index += n;
    return YES;
}

#pragma mark - Grammar

- (NSArray<MPDataNode *> *)parseDocument
{
    // A byte order mark survives UTF-8 decoding as U+FEFF; it is encoding
    // metadata, not content.
    if (_length && _chars[0] == 0xFEFF)
        _index = _lineStart = 1;
    [self skipWhitespace];
    if (_index >= _length)
    {
        return [self fail:NSLocalizedString(
            @"The file has no JSON value.", @"JSON error: empty document")];
    }
    MPDataNode *root = [self parseValueAtDepth:0];
    if (!root)
        return nil;
    [self skipWhitespace];
    if (_index < _length)
    {
        return [self failExpecting:NSLocalizedString(
            @"the end of the file after the top-level value",
            @"JSON error: trailing content")];
    }
    return @[root];
}

- (MPDataNode *)parseValueAtDepth:(NSUInteger)depth
{
    if (_index >= _length)
        return [self failExpecting:NSLocalizedString(
            @"a value", @"JSON error: expected a value")];

    NSUInteger line = _line;
    unichar c = _chars[_index];
    switch (c)
    {
        case '{':
            return [self parseObjectAtDepth:depth];
        case '[':
            return [self parseArrayAtDepth:depth];
        case '"':
        {
            NSString *s = [self parseString];
            if (!s)
                return nil;
            return [MPDataNode scalarWithType:MPDataNodeTypeString text:s
                                         line:line];
        }
        case 't':
            if ([self consumeLiteral:@"true"])
                return [MPDataNode scalarWithType:MPDataNodeTypeBoolean
                                             text:@"true" line:line];
            break;
        case 'f':
            if ([self consumeLiteral:@"false"])
                return [MPDataNode scalarWithType:MPDataNodeTypeBoolean
                                             text:@"false" line:line];
            break;
        case 'n':
            if ([self consumeLiteral:@"null"])
                return [MPDataNode scalarWithType:MPDataNodeTypeNull
                                             text:@"null" line:line];
            break;
        default:
            if (c == '-' || (c >= '0' && c <= '9'))
                return [self parseNumber];
            break;
    }
    return [self failExpecting:NSLocalizedString(
        @"a value", @"JSON error: expected a value")];
}

- (BOOL)enterContainerAtDepth:(NSUInteger)depth
{
    if (depth + 1 > self.maximumDepth)
    {
        NSString *format = NSLocalizedString(
            @"Values are nested more than %lu levels deep.",
            @"Data error: nesting limit");
        [self failWithCode:MPDataReaderErrorTooDeep message:
            [NSString stringWithFormat:format,
                (unsigned long)self.maximumDepth]];
        return NO;
    }
    return YES;
}

- (MPDataNode *)parseObjectAtDepth:(NSUInteger)depth
{
    if (![self enterContainerAtDepth:depth])
        return nil;
    NSUInteger line = _line;
    _index++;   // {
    NSMutableArray<MPDataEntry *> *entries = [NSMutableArray array];
    [self skipWhitespace];
    if (_index < _length && _chars[_index] == '}')
    {
        _index++;
        return [MPDataNode mappingWithEntries:entries line:line];
    }
    while (YES)
    {
        [self skipWhitespace];
        if (_index >= _length || _chars[_index] != '"')
            return [self failExpecting:NSLocalizedString(
                @"a quoted key", @"JSON error: expected an object key")];
        NSUInteger keyLine = _line;
        NSString *key = [self parseString];
        if (!key)
            return nil;
        [self skipWhitespace];
        if (_index >= _length || _chars[_index] != ':')
            return [self failExpecting:@"“:”"];
        _index++;
        [self skipWhitespace];
        MPDataNode *value = [self parseValueAtDepth:depth + 1];
        if (!value)
            return nil;
        MPDataNode *keyNode =
            [MPDataNode scalarWithType:MPDataNodeTypeString text:key
                                  line:keyLine];
        [entries addObject:[MPDataEntry entryWithKey:keyNode value:value]];
        [self skipWhitespace];
        if (_index < _length && _chars[_index] == ',')
        {
            _index++;
            continue;
        }
        if (_index < _length && _chars[_index] == '}')
        {
            _index++;
            return [MPDataNode mappingWithEntries:entries line:line];
        }
        return [self failExpecting:@"“,” or “}”"];
    }
}

- (MPDataNode *)parseArrayAtDepth:(NSUInteger)depth
{
    if (![self enterContainerAtDepth:depth])
        return nil;
    NSUInteger line = _line;
    _index++;   // [
    NSMutableArray<MPDataNode *> *items = [NSMutableArray array];
    [self skipWhitespace];
    if (_index < _length && _chars[_index] == ']')
    {
        _index++;
        return [MPDataNode sequenceWithItems:items line:line];
    }
    while (YES)
    {
        [self skipWhitespace];
        MPDataNode *item = [self parseValueAtDepth:depth + 1];
        if (!item)
            return nil;
        [items addObject:item];
        [self skipWhitespace];
        if (_index < _length && _chars[_index] == ',')
        {
            _index++;
            continue;
        }
        if (_index < _length && _chars[_index] == ']')
        {
            _index++;
            return [MPDataNode sequenceWithItems:items line:line];
        }
        return [self failExpecting:@"“,” or “]”"];
    }
}

- (BOOL)isDigitAt:(NSUInteger)i
{
    return i < _length && _chars[i] >= '0' && _chars[i] <= '9';
}

- (MPDataNode *)parseNumber
{
    NSUInteger line = _line;
    NSUInteger start = _index;
    if (_chars[_index] == '-')
        _index++;
    if (![self isDigitAt:_index])
        return [self failExpecting:NSLocalizedString(
            @"a digit", @"JSON error: expected a digit")];
    if (_chars[_index] == '0')
    {
        _index++;
        if ([self isDigitAt:_index])
            return [self fail:NSLocalizedString(
                @"Numbers cannot have leading zeros.",
                @"JSON error: leading zero")];
    }
    else
    {
        while ([self isDigitAt:_index])
            _index++;
    }
    if (_index < _length && _chars[_index] == '.')
    {
        _index++;
        if (![self isDigitAt:_index])
            return [self failExpecting:NSLocalizedString(
                @"a digit after the decimal point",
                @"JSON error: fraction digits")];
        while ([self isDigitAt:_index])
            _index++;
    }
    if (_index < _length && (_chars[_index] == 'e' || _chars[_index] == 'E'))
    {
        _index++;
        if (_index < _length
                && (_chars[_index] == '+' || _chars[_index] == '-'))
            _index++;
        if (![self isDigitAt:_index])
            return [self failExpecting:NSLocalizedString(
                @"a digit in the exponent", @"JSON error: exponent digits")];
        while ([self isDigitAt:_index])
            _index++;
    }
    NSString *text = [[NSString alloc] initWithCharacters:_chars + start
                                                   length:_index - start];
    return [MPDataNode scalarWithType:MPDataNodeTypeNumber text:text line:line];
}

- (BOOL)readHex4:(unichar *)out
{
    if (_index + 4 > _length)
        return NO;
    unichar value = 0;
    for (NSUInteger i = 0; i < 4; i++)
    {
        unichar c = _chars[_index + i];
        value <<= 4;
        if (c >= '0' && c <= '9')
            value |= (c - '0');
        else if (c >= 'a' && c <= 'f')
            value |= (c - 'a' + 10);
        else if (c >= 'A' && c <= 'F')
            value |= (c - 'A' + 10);
        else
            return NO;
    }
    _index += 4;
    *out = value;
    return YES;
}

- (NSString *)parseString
{
    _index++;   // opening quote
    NSMutableString *result = [NSMutableString string];
    NSUInteger runStart = _index;
    while (YES)
    {
        if (_index >= _length)
            return [self fail:NSLocalizedString(
                @"A string is missing its closing quote.",
                @"JSON error: unterminated string")];
        unichar c = _chars[_index];
        if (c == '"')
        {
            [result appendString:[[NSString alloc]
                initWithCharacters:_chars + runStart
                            length:_index - runStart]];
            _index++;
            return result;
        }
        if (c < 0x20)
        {
            return [self fail:NSLocalizedString(
                @"Strings cannot contain line breaks or control characters; "
                @"escape them (for example \\n).",
                @"JSON error: raw control character in string")];
        }
        if (c != '\\')
        {
            _index++;
            continue;
        }

        [result appendString:[[NSString alloc]
            initWithCharacters:_chars + runStart length:_index - runStart]];
        _index++;   // backslash
        if (_index >= _length)
            return [self fail:NSLocalizedString(
                @"A string is missing its closing quote.",
                @"JSON error: unterminated string")];
        unichar e = _chars[_index++];
        switch (e)
        {
            case '"':  [result appendString:@"\""]; break;
            case '\\': [result appendString:@"\\"]; break;
            case '/':  [result appendString:@"/"];  break;
            case 'b':  [result appendString:@"\b"]; break;
            case 'f':  [result appendString:@"\f"]; break;
            case 'n':  [result appendString:@"\n"]; break;
            case 'r':  [result appendString:@"\r"]; break;
            case 't':  [result appendString:@"\t"]; break;
            case 'u':
            {
                unichar u = 0;
                if (![self readHex4:&u])
                    return [self fail:NSLocalizedString(
                        @"\\u must be followed by four hexadecimal digits.",
                        @"JSON error: bad unicode escape")];
                // Lone surrogates are kept as written: RFC 8259 allows the
                // escape, and dropping it would change what the file says.
                [result appendFormat:@"%C", u];
                break;
            }
            default:
                _index--;
                return [self fail:[NSString stringWithFormat:
                    NSLocalizedString(@"“\\%C” is not a valid escape.",
                                      @"JSON error: bad escape"), e]];
        }
        runStart = _index;
    }
}

@end


@implementation MPJSONDataReader

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _maximumDepth = kMPJSONDefaultMaximumDepth;
    return self;
}

- (NSArray<MPDataNode *> *)documentsFromString:(NSString *)text
                                         error:(NSError **)error
{
    MPJSONParse *parse = [[MPJSONParse alloc] initWithString:text];
    parse.maximumDepth = self.maximumDepth;
    NSArray *documents = [parse parseDocument];
    if (!documents && error)
        *error = parse.error;
    return documents;
}

@end
