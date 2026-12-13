// Phase 0, experiment 002: native C++ Calc add-in (MSVC, "mscx" UNO environment).
//
// =JLTEST(x) returns x + 1 (Phase 0 success criterion). The CPP* functions
// repeat key probes of experiment 001 natively. Every call is appended to the
// file named by CALLFROMODS_PROBE_LOG (if set), so results can be compared with
// the Python probe.
//
// Test code: not the production component.

#include <chrono>
#include <cstdlib>
#include <fstream>
#include <mutex>
#include <thread>
#include <vector>

#include <cppuhelper/factory.hxx>
#include <cppuhelper/implbase1.hxx>
#include <cppuhelper/implbase4.hxx>
#include <cppuhelper/supportsservice.hxx>
#include <osl/thread.h>
#include <rtl/ref.hxx>
#include <rtl/ustrbuf.hxx>
#include <uno/environment.h>
#include <uno/lbnames.h>

#include <com/sun/star/beans/XPropertySet.hpp>
#include <com/sun/star/frame/XModel.hpp>
#include <com/sun/star/lang/XServiceInfo.hpp>
#include <com/sun/star/lang/XServiceName.hpp>
#include <com/sun/star/lang/XSingleComponentFactory.hpp>
#include <com/sun/star/sheet/ResultEvent.hpp>
#include <com/sun/star/sheet/XAddIn.hpp>
#include <com/sun/star/sheet/XResultListener.hpp>
#include <com/sun/star/sheet/XVolatileResult.hpp>
#include <com/sun/star/uno/XComponentContext.hpp>
#include <org/julialang/callfromods/jltest/XJLTest.hpp>

namespace css = ::com::sun::star;
using rtl::OString;
using rtl::OUString;
using rtl::OUStringBuffer;
using rtl::OUStringToOString;
using css::uno::Any;
using css::uno::Reference;
using css::uno::Sequence;
using css::uno::XInterface;
using org::julialang::callfromods::jltest::XJLTest;

namespace {

constexpr char IMPL_NAME[] = "org.julialang.callfromods.jltest.JLTestAddIn";
constexpr char SERVICE_NAME[] = "org.julialang.callfromods.jltest.JLTestAddIn";
constexpr char ADDIN_SERVICE[] = "com.sun.star.sheet.AddIn";

Sequence<OUString> serviceNames()
{
    Sequence<OUString> s(2);
    s.getArray()[0] = OUString::createFromAscii(SERVICE_NAME);
    s.getArray()[1] = OUString::createFromAscii(ADDIN_SERVICE);
    return s;
}

// ---------------------------------------------------------------- logging
std::mutex g_logMutex;

void log(const OUString& msg)
{
    const char* path = std::getenv("CALLFROMODS_PROBE_LOG");
    if (!path)
        return;
    std::lock_guard<std::mutex> guard(g_logMutex);
    std::ofstream f(path, std::ios::app | std::ios::binary);
    auto now = std::chrono::system_clock::now().time_since_epoch();
    auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    f << ms << " [cpp tid=" << osl_getThreadIdentifier(nullptr) << "] "
      << OUStringToOString(msg, RTL_TEXTENCODING_UTF8).getStr() << "\n";
}

OUString describe(const Any& a)
{
    OUStringBuffer b(a.getValueTypeName());
    b.append(":");
    switch (a.getValueTypeClass())
    {
        case css::uno::TypeClass_DOUBLE: { double d = 0; a >>= d; b.append(d); break; }
        case css::uno::TypeClass_STRING: { OUString s; a >>= s; b.append("'" + s + "'"); break; }
        case css::uno::TypeClass_BOOLEAN: { bool v = false; a >>= v; b.append(v ? "true" : "false"); break; }
        case css::uno::TypeClass_LONG: { sal_Int32 v = 0; a >>= v; b.append(v); break; }
        case css::uno::TypeClass_SEQUENCE:
        {
            Sequence<Sequence<Any>> s;
            if (a >>= s)
                b.append(OUString::number(s.getLength()) + "x"
                         + OUString::number(s.getLength() ? s[0].getLength() : 0));
            break;
        }
        default: break;
    }
    return b.makeStringAndClear();
}

// ------------------------------------------------------- XVolatileResult
class Result : public cppu::WeakImplHelper1<css::sheet::XVolatileResult>
{
    std::mutex m_mutex;
    OUString m_name;
    OUString m_value;
    std::vector<Reference<css::sheet::XResultListener>> m_listeners;
    bool m_started = false;

    css::sheet::ResultEvent event()
    {
        css::sheet::ResultEvent e;
        e.Source = static_cast<cppu::OWeakObject*>(this);
        std::lock_guard<std::mutex> g(m_mutex);
        e.Value <<= m_value;
        return e;
    }

public:
    explicit Result(const OUString& name) : m_name(name), m_value("initial:" + name) {}

    void SAL_CALL addResultListener(const Reference<css::sheet::XResultListener>& l) override
    {
        log("volatile.addResultListener " + m_name);
        bool start = false;
        {
            std::lock_guard<std::mutex> g(m_mutex);
            m_listeners.push_back(l);
            start = !m_started;
            m_started = true;
        }
        l->modified(event());
        if (start)
        {
            rtl::Reference<Result> self(this);
            std::thread([self] {
                std::this_thread::sleep_for(std::chrono::seconds(2));
                self->push();
            }).detach();
        }
    }

    void SAL_CALL removeResultListener(const Reference<css::sheet::XResultListener>& l) override
    {
        log("volatile.removeResultListener " + m_name);
        std::lock_guard<std::mutex> g(m_mutex);
        for (auto it = m_listeners.begin(); it != m_listeners.end(); ++it)
            if (*it == l) { m_listeners.erase(it); break; }
    }

    // Called on a std::thread, i.e. NOT Calc's main thread.
    void push()
    {
        std::vector<Reference<css::sheet::XResultListener>> copy;
        {
            std::lock_guard<std::mutex> g(m_mutex);
            m_value = "updated:" + m_name;
            copy = m_listeners;
        }
        log("volatile.push " + m_name + " listeners=" + OUString::number(sal_Int32(copy.size())));
        css::sheet::ResultEvent e = event();
        for (auto& l : copy)
        {
            try { l->modified(e); }
            catch (const css::uno::Exception& ex) { log("volatile.push failed: " + ex.Message); }
        }
    }
};

// ------------------------------------------------------------- the add-in
struct FunctionInfo { const char* prog; const char* display; const char* description; };
const FunctionInfo FUNCTIONS[] = {
    { "jlTest", "JLTEST", "Returns x + 1 (CallFromODS Phase 0 test)" },
    { "cppType", "CPPTYPE", "UNO type and value of the argument" },
    { "cppArray", "CPPARRAY", "Describe a range passed by value" },
    { "cppVarargs", "CPPVARARGS", "Varargs test" },
    { "cppReturn", "CPPRETURN", "Return a value of the given kind" },
    { "cppVolatile", "CPPVOLATILE", "Push-update result" },
    { "cppThread", "CPPTHREAD", "Calling thread" },
    { "cppDocUrl", "CPPDOCURL", "Document URL via the hidden argument" },
};

const FunctionInfo* byProg(const OUString& prog)
{
    for (const auto& f : FUNCTIONS)
        if (prog.equalsAscii(f.prog))
            return &f;
    return nullptr;
}

class JLTestAddIn : public cppu::WeakImplHelper4<XJLTest, css::sheet::XAddIn,
                                                 css::lang::XServiceName, css::lang::XServiceInfo>
{
    css::lang::Locale m_locale;
    std::mutex m_mutex;
    std::vector<std::pair<OUString, rtl::Reference<Result>>> m_results;
    oslThreadIdentifier m_firstThread = 0;

public:
    JLTestAddIn() { log("JLTestAddIn constructed"); }

    // XJLTest
    double SAL_CALL jlTest(double x) override
    {
        log("jlTest " + OUString::number(x));
        return x + 1.0;
    }

    OUString SAL_CALL cppType(const Any& x) override
    {
        OUString d = describe(x);
        log("cppType " + d);
        return d;
    }

    OUString SAL_CALL cppArray(const Sequence<Sequence<Any>>& x) override
    {
        OUStringBuffer b;
        b.append(OUString::number(x.getLength()) + "x"
                 + OUString::number(x.getLength() ? x[0].getLength() : 0));
        for (const auto& row : x)
            for (const auto& v : row)
                b.append(" | " + describe(v));
        OUString d = b.makeStringAndClear();
        log("cppArray " + d);
        return d;
    }

    OUString SAL_CALL cppVarargs(const OUString& fn, const Sequence<Any>& args) override
    {
        OUStringBuffer b("fn=" + fn + " n=" + OUString::number(args.getLength()));
        for (const auto& a : args)
            b.append(" " + describe(a));
        OUString d = b.makeStringAndClear();
        log("cppVarargs " + d);
        return d;
    }

    Any SAL_CALL cppReturn(sal_Int32 kind) override
    {
        log("cppReturn " + OUString::number(kind));
        switch (kind)
        {
            case 0: return Any(true);
            case 1: return Any(false);
            case 2: return Any();
            default: return Any(1.0);
        }
    }

    Reference<css::sheet::XVolatileResult> SAL_CALL cppVolatile(const OUString& name) override
    {
        log("cppVolatile " + name);
        std::lock_guard<std::mutex> g(m_mutex);
        for (auto& [n, r] : m_results)
            if (n == name)
                return Reference<css::sheet::XVolatileResult>(r.get());  // same args -> same object, or Calc may loop
        rtl::Reference<Result> r(new Result(name));
        m_results.emplace_back(name, r);
        return Reference<css::sheet::XVolatileResult>(r.get());
    }

    OUString SAL_CALL cppThread(const Any&) override
    {
        oslThreadIdentifier tid = osl_getThreadIdentifier(nullptr);
        if (!m_firstThread)
            m_firstThread = tid;
        OUString d = "tid=" + OUString::number(sal_Int64(tid))
                     + OUString::createFromAscii(tid == m_firstThread ? " (same as first call)"
                                                                      : " (DIFFERENT from first call)");
        log("cppThread " + d);
        return d;
    }

    OUString SAL_CALL cppDocUrl(const Reference<css::beans::XPropertySet>& doc) override
    {
        Reference<css::frame::XModel> model(doc, css::uno::UNO_QUERY);
        OUString d = model.is() ? "url=" + model->getURL() : OUString("no XModel");
        log("cppDocUrl " + d);
        return d;
    }

    // XAddIn
    OUString SAL_CALL getProgrammaticFuntionName(const OUString& display) override  // sic
    {
        for (const auto& f : FUNCTIONS)
            if (display.equalsIgnoreAsciiCaseAscii(f.display))
                return OUString::createFromAscii(f.prog);
        return OUString();
    }
    OUString SAL_CALL getDisplayFunctionName(const OUString& prog) override
    {
        const FunctionInfo* f = byProg(prog);
        return f ? OUString::createFromAscii(f->display) : OUString();
    }
    OUString SAL_CALL getFunctionDescription(const OUString& prog) override
    {
        const FunctionInfo* f = byProg(prog);
        return f ? OUString::createFromAscii(f->description) : OUString();
    }
    OUString SAL_CALL getDisplayArgumentName(const OUString&, sal_Int32 n) override
    {
        return "arg" + OUString::number(n + 1);
    }
    OUString SAL_CALL getArgumentDescription(const OUString&, sal_Int32 n) override
    {
        return "Argument " + OUString::number(n + 1);
    }
    OUString SAL_CALL getProgrammaticCategoryName(const OUString&) override { return "Add-In"; }
    OUString SAL_CALL getDisplayCategoryName(const OUString&) override { return "Add-In"; }

    // XLocalizable
    void SAL_CALL setLocale(const css::lang::Locale& l) override { m_locale = l; }
    css::lang::Locale SAL_CALL getLocale() override { return m_locale; }

    // XServiceName
    OUString SAL_CALL getServiceName() override { return OUString::createFromAscii(SERVICE_NAME); }

    // XServiceInfo
    OUString SAL_CALL getImplementationName() override { return OUString::createFromAscii(IMPL_NAME); }
    sal_Bool SAL_CALL supportsService(const OUString& name) override
    {
        return cppu::supportsService(this, name);
    }
    Sequence<OUString> SAL_CALL getSupportedServiceNames() override
    {
        return serviceNames();
    }
};

Reference<XInterface> SAL_CALL create(const Reference<css::uno::XComponentContext>&)
{
    return static_cast<cppu::OWeakObject*>(new JLTestAddIn);
}

} // namespace

// ------------------------------------------------------- component exports
extern "C" SAL_DLLPUBLIC_EXPORT void SAL_CALL
component_getImplementationEnvironment(char const** ppEnvTypeName, uno_Environment**)
{
    *ppEnvTypeName = CPPU_CURRENT_LANGUAGE_BINDING_NAME;  // "mscx" with MSVC x64
}

extern "C" SAL_DLLPUBLIC_EXPORT void* SAL_CALL
component_getFactory(char const* pImplName, void*, void*)
{
    if (rtl_str_compare(pImplName, IMPL_NAME) != 0)
        return nullptr;
    Reference<css::lang::XSingleComponentFactory> f = cppu::createSingleComponentFactory(
        create, OUString::createFromAscii(IMPL_NAME),
        serviceNames());
    f->acquire();
    return f.get();
}
