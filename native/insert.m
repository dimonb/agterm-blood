// `insert`: types into the focused field of a page the way the keyboard does, after the page has said that the
// field takes the text whole, and asks it afterwards whether the field holds it.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

static WKContentWorld *insert_world(void) { return [WKContentWorld worldWithName:@"agterm-insert"]; }

// WebKit does not tell a native caller about a composition, so the page keeps track of its own.
static NSString *const kTrack = @"globalThis.agtermInsert=null;let composing=false;"
    "addEventListener('compositionstart',e=>{if(e.isTrusted)composing=true},true);"
    "addEventListener('compositionend',e=>{if(e.isTrusted)composing=false},true);"
    "globalThis.agtermComposing=()=>composing;";

// Through the prototypes: an element named activeElement hides the document's own property.
static NSString *const kFocused = @"const drop=s=>{clearTimeout(s.timer);s.node.removeEventListener('input',s.heard);"
    "if(globalThis.agtermInsert===s)globalThis.agtermInsert=null};"
    "const active=(p,r)=>Object.getOwnPropertyDescriptor(p,'activeElement').get.call(r);"
    "let node=active(Document.prototype,document);"
    "while(node&&node.shadowRoot&&active(ShadowRoot.prototype,node.shadowRoot))node=active(ShadowRoot.prototype,node.shadowRoot);";

static NSString *const kCheck = @"if(globalThis.agtermComposing&&globalThis.agtermComposing())return 'composition in progress';"
    "if(node instanceof HTMLIFrameElement||node instanceof HTMLFrameElement)return 'field is in a frame';"
    "const area=node instanceof HTMLTextAreaElement;"
    "if(!area&&!(node instanceof HTMLInputElement))return 'no text field is focused';"
    "if(node.readOnly||node.disabled)return 'field is read-only';"
    "const a=node.selectionStart,b=node.selectionEnd;"
    "if(typeof a!=='number'||typeof b!=='number')return 'no text field is focused';"
    "if(!area&&/[\\r\\n]/.test(text))return 'field takes one line';"
    "const v=node.value;"
    "if(node.maxLength>=0&&v.length-(b-a)+text.length>node.maxLength)return \"text exceeds the field's limit\";"
    "if(globalThis.agtermInsert)drop(globalThis.agtermInsert);"
    "const s={token,node,want:v.slice(0,a)+text+v.slice(b),typed:false};"
    "s.heard=e=>{if(e.isTrusted)s.typed=true};node.addEventListener('input',s.heard);"
    "s.timer=setTimeout(()=>drop(s),15000);globalThis.agtermInsert=s;return 'ready';";

static NSString *const kVerify = @"const s=globalThis.agtermInsert;if(!s||s.token!==token)return 'lost';drop(s);"
    "return node===s.node&&s.typed&&s.node.value===s.want?node instanceof HTMLTextAreaElement?'confirmed lines':'confirmed':'changed';";

void agb_insert_track(WKUserContentController *ucc) {
    [ucc addUserScript:[[WKUserScript alloc] initWithSource:kTrack injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                           forMainFrameOnly:YES inContentWorld:insert_world()]];
}

static NSString *ask_page(WKWebView *web, NSString *script, NSDictionary *args) {
    id got = agb_page_ask(web, [kFocused stringByAppendingString:script], args, insert_world(), NULL);
    return [got isKindOfClass:NSString.class] ? got : nil;
}

uint64_t agb_window_key(uint64_t win) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    return w && NSApp.keyWindow == w;
}

// Why the page does not have the keyboard, or nil. `any` skips the key window, for a hidden test window.
static NSString *lost(uint64_t ident, uint64_t win, BOOL any) {
    WKWebView *web = agb_page_web(ident);
    if (!any && !agb_window_key(win)) return @"window is not the key window";
    if (!web || web.window != agb_window(win) || web.isHiddenOrHasHiddenAncestor) return @"page is not on top";
    return agb_holds_keys(web) ? nil : @"field does not have focus";
}

/// Answers with nothing when the field holds the text, else with a letter and why: `r` nothing was typed, `u` nobody knows,
/// `s` the text is there but Return was not pressed. Returns the size. `submit` is one of `NV_SUBMIT_*`: for the page of a
/// review it presses Command-Return in a field of several lines, which is a note or a reply: Return only adds a line there.
uint64_t agb_insert(uint64_t ident, uint64_t win, uint64_t any, uint64_t submit, const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *what = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] ?: @"";
        NSString *token = NSUUID.UUID.UUIDString, *said = nil, *why = lost(ident, win, any != 0);
        WKWebView *web = agb_page_web(ident);
        if (!why) {
            NSString *check = ask_page(web, kCheck, @{ @"text" : what, @"token" : token });
            why = !check ? @"the page did not answer" : [check isEqualToString:@"ready"] ? lost(ident, win, any != 0) : check;
        }
        if (why) said = [@"r" stringByAppendingString:why];
        else {
            [(id)web insertText:what];
            NSString *holds = ask_page(web, kVerify, @{ @"token" : token });
            if (![holds hasPrefix:@"confirmed"]) said = @"u";
            else if (submit != NV_SUBMIT_NONE) {
                why = lost(ident, win, any != 0);
                NSWindow *w = web.window;
                NSEventModifierFlags with = submit == NV_SUBMIT_REVIEW && [holds isEqualToString:@"confirmed lines"] ? NSEventModifierFlagCommand : 0;
                for (NSNumber *type in why ? @[] : @[ @(NSEventTypeKeyDown), @(NSEventTypeKeyUp) ]) {
                    NSEvent *event = [NSEvent keyEventWithType:type.unsignedIntegerValue location:NSZeroPoint modifierFlags:with
                        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                        characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
                    // Through the window, as the keyboard's own events go: with Command as a key equivalent first.
                    if (with && event.type == NSEventTypeKeyDown && [w performKeyEquivalent:event]) continue;
                    [w sendEvent:event];
                }
                if (why) said = [@"s" stringByAppendingString:why];
            }
        }
        return agb_answer([said dataUsingEncoding:NSUTF8StringEncoding]);
    }
}
