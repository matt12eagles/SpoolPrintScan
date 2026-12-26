// Just enough of OpenCASCADE's names for Format/STEP.hpp to parse. STEP import itself is left out.
#pragma once
#include <string>
#include <functional>
#include <vector>
#include <map>
typedef bool Standard_Boolean;
struct TopoDS_Shape {};
struct TDocStd_Document {};
struct XCAFDoc_ShapeTool {};
template<class T> struct occt_handle {};
#define Handle(X) occt_handle<X>
struct XCAFApp_Application { static occt_handle<XCAFApp_Application> GetApplication() { return {}; } };
struct Message_ProgressScope {};
struct Message_ProgressIndicator {
    virtual ~Message_ProgressIndicator() = default;
    virtual Standard_Boolean UserBreak() { return false; }
    virtual void Show(const Message_ProgressScope &, const Standard_Boolean) {}
    double GetPosition() const { return 0; }
};
