// What a page offers with `agterm.expose`, the calls of it, and what it tells scripts with `agterm.emit`. The app keeps the list and the
// time, see `src/page_calls.blood` and `src/page_emit.blood`; here is what runs in the page. Nothing waits for a call: what came of it
// is an event.
#import "agb.h"
#import <WebKit/WebKit.h>

@interface WKWebView (AgbCalls)
/// As the public one, which has `gesture` on: what the page does in the call then counts as a press of the user.
- (void)_callAsyncJavaScript:(NSString *)body arguments:(NSDictionary *)args inFrame:(WKFrameInfo *)frame inContentWorld:(WKContentWorld *)world
             withUserGesture:(BOOL)gesture completionHandler:(void (^)(id, NSError *))done;
@end

/// The `expose` and `emit` of a page and the function that calls what it offers, as agterm has them. The token of a registration keeps a late
/// call from a handler that took the place of the one it was for. `encode` bounds an answer and refuses what JSON cannot
/// carry, other than undefined. The page can change what these scripts stand on, so nothing they send is trusted here.
static NSString *const kMembers = @"(()=>{"
    "const handler=webkit.messageHandlers.agtermCalls,methods=new Map(),groups=new Map(),waiting=new Map(),MOST=%llu;"
    "const oversized=new Error(`the answer is larger than ${MOST} bytes`);"
    "const plain=v=>{if(v===null||typeof v!=='object')return false;const p=Object.getPrototypeOf(v);return p===null||Object.getPrototypeOf(p)===null};"
    "const named=n=>typeof n==='string'&&n!==''&&!/[\\s.:\\p{Cc}\\p{Cf}\\p{Cs}]/u.test(n);"
    "const expose=async(group,handlers)=>{"
    "if(!named(group))throw new TypeError('expose: the group needs a name without spaces, dots or colons');"
    "const entries=plain(handlers)?Object.entries(handlers):[];"
    "if(entries.length===0)throw new TypeError('expose: pass a plain object of functions');"
    "for(const[name,run]of entries){"
    "if(!named(name)||typeof run!=='function')throw new TypeError(`expose: ${group}.${name} is not a named function`);"
    "if(methods.has(`${group}.${name}`))throw new Error(`expose: ${group}.${name} is already registered`)}"
    "const token=crypto.getRandomValues(new Uint32Array(4)).join('-');"
    "const names=entries.map(([name])=>`${group}.${name}`);"
    "const drop=()=>{if(groups.delete(token))for(const name of names)methods.delete(name)};"
    "groups.set(token,names);"
    "for(const[name,run]of entries)methods.set(`${group}.${name}`,{token,run:params=>run.call(handlers,params)});"
    "try{await handler.postMessage({token,names})}catch(error){drop();throw error}"
    "return async()=>{drop();await handler.postMessage({token,names:[]})}};"
    // Back can bring a document to life again, after the app forgot what it had offered.
    "addEventListener('pageshow',e=>{if(e.persisted)for(const[token,names]of groups)handler.postMessage({token,names}).catch(()=>{})});"
    "const encode=value=>{"
    "const above=new Set();let length=0;"
    "const sized=text=>{length+=text.length;if(length>MOST)throw oversized;return text};"
    "const write=v=>{"
    "if(v===undefined)return sized('null');"
    "if(v===null||typeof v==='boolean'||Number.isFinite(v))return sized(JSON.stringify(v));"
    "if(typeof v==='string'){if(v.length>MOST)throw oversized;return sized(JSON.stringify(v))}"
    "const list=Array.isArray(v);"
    "if(!list&&!plain(v))throw new TypeError('the answer holds a value that is not JSON');"
    "if(above.has(v))throw new TypeError('the answer refers to itself');"
    "above.add(v);sized('[]');const parts=[];"
    "const add=(key,item)=>{if(parts.length>0)sized(',');parts.push(key+write(item))};"
    "if(list)for(let i=0;i<v.length;i+=1)add('',v[i]);"
    "else for(const key of Object.keys(v)){const item=v[key];if(item!==undefined)add(sized(JSON.stringify(key)+':'),item)}"
    "above.delete(v);return list?`[${parts.join(',')}]`:`{${parts.join(',')}}`};"
    "const json=write(value);"
    "if(new TextEncoder().encode(json).length>MOST)throw oversized;return json};"
    "const describe=error=>{try{return String(error instanceof Error?error.message:error).slice(0,1000)}catch{return 'the handler failed'}};"
    "const invoke=async(token,method,params)=>{"
    "const entry=methods.get(method);"
    "if(!entry||entry.token!==token)return{code:'no_method',error:`${method} is no longer registered`};"
    "try{return{json:encode(await entry.run(JSON.parse(params)))}}"
    "catch(error){return{code:error===oversized?'too_large':'failed',error:describe(error)}}};"
    "Object.defineProperty(window,'__agtermInvoke',{value:(token,method,params,wait)=>{"
    // Held until it settles or its caller's time is over: WebKit fails a call whose promise was collected, which would read as a
    // document that went away.
    "const now=performance.now();for(const[answer,until]of waiting)if(until<=now)waiting.delete(answer);"
    "if(waiting.size>=%llu)return{code:'busy',error:'the page has %llu calls unfinished'};"
    "const answer=invoke(token,method,params),done=()=>waiting.delete(answer);"
    "waiting.set(answer,now+wait);answer.then(done,done);return answer}});"
    "%@return{expose,emit}})()";

/// `emit` holds back a page that sends too much by mistake, so that this costs nobody but the page; the app counts for itself.
static NSString *const kEmit = @""
    "const tooLarge=new Error('emit: the event name and data are larger than %llu bytes'),tooMany=new Error('emit: the page sends too many events, more than %llu in a second');"
    "let room=%llu,since=performance.now();"
    "const emit=async(event,data)=>{"
    "if(typeof event!=='string')throw new TypeError('emit: pass an event name, such as comments.changed');"
    "const body={event};"
    "if(data!==undefined){body.data=JSON.stringify(data);"
    "if(body.data===undefined)throw new TypeError('emit: the data is not JSON');"
    "if(body.data.length>%llu)throw tooLarge}"
    "const now=performance.now();room=Math.min(%llu,room+(now-since)*%llu/1000);since=now;"
    "if(room<1)throw tooMany;room-=1;"
    "await handler.postMessage(body)};";

/// Of a page that another Mac shows: what it offers is for nobody there, but its script goes on as at home.
static NSString *const kAway = @"(()=>{const handler=webkit.messageHandlers.agtermCalls,expose=async()=>async()=>{};%@return{expose,emit}})()";

/// The most characters of an error of a page, and of the token of a registration.
static const NSUInteger kMostError = 1000, kMostToken = 64;

BOOL agb_calls_taken(uint64_t flags) {
    return agb_calls_heard(flags) && !(flags & NV_AWAY);
}

BOOL agb_calls_heard(uint64_t flags) { return (flags & NV_SCRIPT) && (flags & NV_BRIDGE) && !(flags & (NV_PANEL | NV_VIEWER)); }

NSString *agb_calls_script(uint64_t flags) {
    if (!agb_calls_heard(flags)) return @"{}";
    NSString *emit = [NSString stringWithFormat:kEmit, (uint64_t)NV_MOST_EVENT, (uint64_t)NV_EVENT_RATE, (uint64_t)NV_EVENT_BUNCH, (uint64_t)NV_MOST_EVENT,
                                                (uint64_t)NV_EVENT_BUNCH, (uint64_t)NV_EVENT_RATE];
    if (flags & NV_AWAY) return [NSString stringWithFormat:kAway, emit];
    return [NSString stringWithFormat:kMembers, (uint64_t)NV_MOST_ANSWER, (uint64_t)NV_MOST_CALLS, (uint64_t)NV_MOST_CALLS, emit];
}

NSDictionary *agb_calls_offer(WKScriptMessage *m, NSString **why) {
    *why = @"invalid registration";
    NSDictionary *body = [m.body isKindOfClass:NSDictionary.class] ? m.body : nil;
    NSString *token = body[@"token"];
    NSArray *names = body[@"names"];
    if (![token isKindOfClass:NSString.class] || !token.length || token.length > kMostToken || ![names isKindOfClass:NSArray.class]) return nil;
    for (id name in names) if (![name isKindOfClass:NSString.class]) return nil;
    // An event cannot carry half of a pair of surrogates.
    if (![NSJSONSerialization isValidJSONObject:@[ token, names ]]) return nil;
    *why = [NSString stringWithFormat:@"expose: a page offers at most %llu methods, with names of at most %llu bytes", (uint64_t)NV_MOST_METHODS, (uint64_t)NV_MOST_NAME];
    if (names.count > NV_MOST_METHODS) return nil;
    for (NSString *name in names) if (name.length > NV_MOST_NAME) return nil;
    return @{ @"under" : token, @"names" : names };
}

BOOL agb_calls_emits(WKScriptMessage *m) { return [m.body isKindOfClass:NSDictionary.class] && m.body[@"event"] != nil; }

NSDictionary *agb_calls_emit(WKScriptMessage *m, NSString **why) {
    NSString *name = m.body[@"event"], *data = m.body[@"data"];
    *why = @"emit: the event name must be group.event, without spaces or colons";
    if (![name isKindOfClass:NSString.class]) return nil;
    *why = @"emit: the data must be JSON nested at most 64 levels deep";
    if (data && ![data isKindOfClass:NSString.class]) return nil;
    // The app counts the bytes, of which there are no fewer. What is far too large does not get there.
    *why = [NSString stringWithFormat:@"emit: the event name and data are larger than %llu bytes", (uint64_t)NV_MOST_EVENT];
    if (name.length + data.length > NV_MOST_EVENT) return nil;
    // An event cannot carry half of a pair of surrogates, and in JSON there is none.
    *why = @"emit: the data must be JSON nested at most 64 levels deep";
    if (data && ![agb_whole(data) isEqual:data]) return nil;
    return data ? @{ @"name" : agb_whole(name), @"data" : data } : @{ @"name" : agb_whole(name) };
}

NSString *agb_whole(NSString *text) {
    return [text stringByReplacingOccurrencesOfString:@"\\p{Cs}" withString:@"\uFFFD" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}

/// What pages answered, by the number of the call, until the app takes it.
static NSMutableDictionary<NSNumber *, NSData *> *g_answers;

/// The value on one line, or nil when it is no JSON or lies too deep for who reads it. For any thread.
static NSData *one_line(NSString *json) {
    NSMutableData *text = [[json dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (!text || ![NSJSONSerialization JSONObjectWithData:text options:NSJSONReadingFragmentsAllowed error:nil]) return nil;
    // It lets a comma before a closing bracket, a mark of the byte order and -NaN through. A line break is right between two values, and
    // would end the reply.
    uint8_t *p = text.mutableBytes, last = 0;
    BOOL quoted = NO;
    uint64_t depth = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        uint8_t c = p[i];
        if (quoted) {
            // None is right there in UTF-8. With zeros in the first bytes the text was read as UTF-16, where one is a part of a letter.
            if (c < ' ') return nil;
            if (c == '\\') i++;
            else if (c == '"') quoted = NO;
            continue;
        }
        if (c == '\n' || c == '\r' || c == '\t') p[i] = c = ' ';
        if (c == ' ') continue;
        if (c < ' ' || c > '~' || c == 'N') return nil;
        if (c == '"') quoted = YES;
        if ((c == '[' || c == '{') && ++depth > NV_MOST_DEPTH) return nil;
        if (c == ']' || c == '}') {
            if (last == ',') return nil;
            depth--;
        }
        last = c;
    }
    return text;
}

/// The call `n` of a page ends with `code`: its value then waits for `agb_page_called`, or there is an error.
static void ended(uint64_t ident, uint64_t n, NSString *code, NSString *error, NSData *value) {
    if (value) {
        if (!g_answers) g_answers = [NSMutableDictionary new];
        g_answers[@(n)] = value;
    }
    if (!agb_page_tell(ident, @"called", @{ @"call" : @(n), @"code" : code, @"error" : error })) [g_answers removeObjectForKey:@(n)];
}

static void answered(uint64_t ident, uint64_t n, id said) {
    // The page's own function reports each failure of its own, so without its report the document went away.
    if (![said isKindOfClass:NSDictionary.class]) return ended(ident, n, @"gone", @"", nil);
    NSString *json = said[@"json"], *code = said[@"code"], *error = said[@"error"];
    if ([json isKindOfClass:NSString.class]) {
        // A large one takes a while to read, and the window does not wait for it.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL large = json.length > NV_MOST_ANSWER || [json lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > NV_MOST_ANSWER;
            NSData *value = large ? nil : one_line(json);
            dispatch_async(dispatch_get_main_queue(), ^{ ended(ident, n, large ? @"too_large" : value ? @"" : @"not_json", @"", value); });
        });
        return;
    }
    if (![@[ @"no_method", @"busy", @"too_large" ] containsObject:code ?: @""]) code = @"failed";
    if (![error isKindOfClass:NSString.class]) error = @"";
    if (error.length > kMostError) error = [error substringToIndex:[error rangeOfComposedCharacterSequenceAtIndex:kMostError].location];
    ended(ident, n, code, agb_whole(error), nil);
}

/// Tests only: answers with `json` as a value of a page goes to its caller, 0 when it does not.
uint64_t agb_value_test(const uint8_t *json, size_t len) {
    AGB_POOL;
    return agb_answer(one_line(str(json, len)));
}

/// Calls what a page offers as `method` under `token`, with `params`, a JSON object, for a caller who waits `wait` milliseconds. 0
/// without such a page, else the event `called` comes once, unless the page is closed by then. The call is no press of the user, with
/// which a page could bring up the question about a link. Only without WebKit's private method does the public one lend it that.
uint64_t agb_page_call(uint64_t ident, uint64_t n, const uint8_t *token, size_t token_len, const uint8_t *method, size_t method_len,
                       const uint8_t *params, size_t params_len, uint64_t wait) {
    AGB_POOL;
    WKWebView *web = agb_page_web(ident);
    if (!web) return 0;
    NSDictionary *args = @{ @"token" : str(token, token_len), @"method" : str(method, method_len), @"params" : str(params, params_len), @"wait" : @(wait) };
    NSString *body = @"return await window.__agtermInvoke(token,method,params,wait)";
    WKContentWorld *world = WKContentWorld.pageWorld;
    void (^done)(id, NSError *) = ^(id said, NSError *e) { answered(ident, n, said); };
    if ([web respondsToSelector:@selector(_callAsyncJavaScript:arguments:inFrame:inContentWorld:withUserGesture:completionHandler:)])
        [web _callAsyncJavaScript:body arguments:args inFrame:nil inContentWorld:world withUserGesture:NO completionHandler:done];
    else
        [web callAsyncJavaScript:body arguments:args inFrame:nil inContentWorld:world completionHandler:done];
    return 1;
}

/// Answers with the value that the call `n` came to, as JSON on one line, once.
uint64_t agb_page_called(uint64_t n) {
    AGB_POOL;
    NSData *value = g_answers[@(n)];
    [g_answers removeObjectForKey:@(n)];
    return agb_answer(value);
}
