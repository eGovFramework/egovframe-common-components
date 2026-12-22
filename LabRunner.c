// One request per process. No native functions or objects are exported to JS.
#include <JavaScriptCore/JavaScriptCore.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sandbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

enum { SETUP = 70, MEMORY = 71, SYNTAX = 72, MISSING = 73, RUNTIME = 74,
       INVALID = 75, OUTPUT = 76 };
enum { MIB = 1024 * 1024, MAX_OUTPUT = 128 * 1024 };

static void limit(int resource, rlim_t bytes) {
    struct rlimit bounds = {bytes, bytes};
    if (setrlimit(resource, &bounds)) _exit(SETUP);
}

// Darwin rejects small RLIMIT_AS values. Watch physical footprint instead.
static void check_memory(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
        _exit(SETUP);
    if (info.ledger_phys_footprint_peak > 128 * MIB) _exit(MEMORY);
}

static void *watch_memory(void *unused) {
    (void)unused;
    for (;;) {
        check_memory();
        usleep(2000);
    }
}

static JSGlobalContextRef isolate(void) {
    limit(RLIMIT_CORE, 0);
    limit(RLIMIT_CPU, 1);
    limit(RLIMIT_STACK, 4 * MIB);
    if (setenv("JSC_useJIT", "false", 1) || setenv("JSC_useWasm", "false", 1)) _exit(SETUP);
    // JSC initialization needs OS services. Do not read stdin until locked down.
    JSGlobalContextRef ctx = JSGlobalContextCreate(NULL);
    if (!ctx) _exit(SETUP);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (sandbox_init("(version 1)(deny default (with no-log))", 0, NULL)) _exit(SETUP);
#pragma clang diagnostic pop
    check_memory();
    pthread_t watchdog;
    if (pthread_create(&watchdog, NULL, watch_memory, NULL)) _exit(SETUP);
    alarm(2);
    return ctx;
}

static JSValueRef read_json(JSContextRef ctx) {
    static char line[MIB + 2];
    if (!fgets(line, sizeof(line), stdin)) _exit(SETUP);
    JSStringRef text = JSStringCreateWithUTF8CString(line);
    JSValueRef value = JSValueMakeFromJSONString(ctx, text);
    JSStringRelease(text);
    if (!value) _exit(SETUP);
    JSValueProtect(ctx, value);
    return value;
}

static JSValueRef evaluate(JSContextRef ctx, const char *code, JSValueRef *exception) {
    JSStringRef text = JSStringCreateWithUTF8CString(code);
    JSValueRef result = JSEvaluateScript(ctx, text, NULL, NULL, 1, exception);
    JSStringRelease(text);
    return result;
}

static JSValueRef property(JSContextRef ctx, JSObjectRef object, const char *key) {
    JSStringRef name = JSStringCreateWithUTF8CString(key);
    JSValueRef result = JSObjectGetProperty(ctx, object, name, NULL);
    JSStringRelease(name);
    return result;
}

// A thrown object is untrusted. Emit only fixed names and a bounded line,
// never its message, stack, sourceURL or a user-defined string conversion.
static int diagnostic(JSContextRef ctx, JSValueRef exception, int status) {
    if (!exception || !JSValueIsObject(ctx, exception)) return status;
    JSObjectRef error = JSValueToObject(ctx, exception, NULL);
    JSValueRef kind = property(ctx, error, "name");
    if (kind && JSValueIsString(ctx, kind)) {
        static const char *const names[] = {
            "Error", "TypeError", "ReferenceError", "SyntaxError", "RangeError",
            "EvalError", "URIError", "AggregateError"
        };
        JSStringRef name = JSValueToStringCopy(ctx, kind, NULL);
        for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
            if (JSStringIsEqualToUTF8CString(name, names[i])) {
                printf(" · %s", names[i]);
                break;
            }
        }
        JSStringRelease(name);
    }
    JSValueRef location = property(ctx, error, "line");
    if (location && JSValueIsNumber(ctx, location)) {
        double line = JSValueToNumber(ctx, location, NULL);
        if (line >= 1 && line <= 65537 && line == (int)line) printf(" · %d행", (int)line);
    }
    return status;
}

// Capture intrinsics before loading the answer. JSON.stringify alone silently
// drops undefined properties and converts non-finite numbers to null.
static const char encoder[] =
    "(() => { const {stringify} = JSON, {isFinite} = Number, {isArray} = Array,"
    " {getPrototypeOf, prototype} = Object;"
    " return v => stringify(v, (_, x) => {"
    "   if (x === null || typeof x === 'string' || typeof x === 'boolean' || isFinite(x)) return x;"
    "   if (typeof x === 'object' && (isArray(x) || getPrototypeOf(x) === prototype || getPrototypeOf(x) === null)) return x;"
    "   throw 0;"
    " }); })()";

int main(void) {
    JSGlobalContextRef ctx = isolate();
    JSValueRef source = read_json(ctx);
    JSValueRef input = read_json(ctx);
    if (!JSValueIsString(ctx, source)) return SETUP;
    JSStringRef script = JSValueToStringCopy(ctx, source, NULL);
    JSValueRef exception = NULL;
    JSValueRef serializer = evaluate(ctx, encoder, &exception);
    if (exception || !serializer) return SETUP;
    JSObjectRef encode = JSValueToObject(ctx, serializer, NULL);
    JSValueProtect(ctx, encode);

    // Distinguish startup failures from resource termination during evaluation.
    if (write(STDOUT_FILENO, "\n", 1) != 1) return SETUP;
    if (!JSCheckScriptSyntax(ctx, script, NULL, 1, &exception)) return SYNTAX;
    JSEvaluateScript(ctx, script, NULL, NULL, 1, &exception);
    if (exception) return diagnostic(ctx, exception, RUNTIME);
    JSValueRef solve = evaluate(ctx, "typeof solve === 'function' ? solve : null", &exception);
    if (exception || !solve || JSValueIsNull(ctx, solve)) return MISSING;
    JSObjectRef function = JSValueToObject(ctx, solve, NULL);
    JSValueRef answer = JSObjectCallAsFunction(ctx, function, NULL, 1, &input, &exception);
    if (exception || !answer) return diagnostic(ctx, exception, RUNTIME);
    check_memory();
    JSValueRef result = JSObjectCallAsFunction(ctx, encode, NULL, 1, &answer, &exception);
    if (exception || !result || !JSValueIsString(ctx, result)) return INVALID;
    JSStringRef text = JSValueToStringCopy(ctx, result, NULL);
    if (JSStringGetLength(text) > MAX_OUTPUT) return OUTPUT;
    static char output[3 * MAX_OUTPUT + 1];
    size_t size = JSStringGetUTF8CString(text, output, sizeof(output));
    if (!size || size - 1 > MAX_OUTPUT) return OUTPUT;
    check_memory();
    if (fwrite(output, 1, size - 1, stdout) != size - 1) return SETUP;
    return 0;
}
