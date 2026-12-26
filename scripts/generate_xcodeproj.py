#!/usr/bin/env python3
"""
Generates a clean, reproducible ILTimesheet.xcodeproj with zero third-party dependencies.
References the local Swift Package `Packages/ILTimesheetCore` and all SwiftUI app sources
under `App/ILTimesheet`. Compatible with Xcode 16.4 and Xcode 26.x.
"""
import hashlib
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "ILTimesheet.xcodeproj"
PBXPROJ = PROJ_DIR / "project.pbxproj"

def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()

SWIFT_FILES = [
    ("App/ILTimesheet/ILTimesheetApp.swift", "ILTimesheetApp.swift"),
    ("App/ILTimesheet/Auth/SelfHostedAuthManager.swift", "SelfHostedAuthManager.swift"),
    ("App/ILTimesheet/State/AppStore.swift", "AppStore.swift"),
    ("App/ILTimesheet/DesignSystem/DesignSystem.swift", "DesignSystem.swift"),
    ("App/ILTimesheet/Services/CashPaymentSheetPDFRenderer.swift", "CashPaymentSheetPDFRenderer.swift"),
    ("App/ILTimesheet/Views/MainTabView.swift", "MainTabView.swift"),
    ("App/ILTimesheet/Views/AttendanceTabView.swift", "AttendanceTabView.swift"),
    ("App/ILTimesheet/Views/AttendanceSheets.swift", "AttendanceSheets.swift"),
    ("App/ILTimesheet/Views/WorkersTabView.swift", "WorkersTabView.swift"),
    ("App/ILTimesheet/Views/PayrollTabView.swift", "PayrollTabView.swift"),
    ("App/ILTimesheet/Views/ReportsTabView.swift", "ReportsTabView.swift"),
    ("App/ILTimesheet/Views/SettingsAndSyncSheet.swift", "SettingsAndSyncSheet.swift"),
    ("App/ILTimesheet/Views/SiteManagementView.swift", "SiteManagementView.swift"),
]

# Deterministic IDs
PROJECT_ID = uid("project")
MAIN_GROUP_ID = uid("group:main")
APP_GROUP_ID = uid("group:app")
CONFIG_GROUP_ID = uid("group:config")
PRODUCTS_GROUP_ID = uid("group:products")

TARGET_ID = uid("target:ILTimesheet")
APP_PRODUCT_ID = uid("product:ILTimesheet.app")
UITEST_TARGET_ID = uid("target:ILTimesheetUITests")
UITEST_PRODUCT_ID = uid("product:ILTimesheetUITests.xctest")
UITEST_GROUP_ID = uid("group:uitests")
UITEST_SOURCES_PHASE_ID = uid("phase:uitest:sources")
UITEST_FRAMEWORKS_PHASE_ID = uid("phase:uitest:frameworks")
UITEST_RESOURCES_PHASE_ID = uid("phase:uitest:resources")
UITEST_CONFIG_LIST_ID = uid("configlist:uitest")
UITEST_DEBUG_CONFIG_ID = uid("config:uitest:Debug")
UITEST_RELEASE_CONFIG_ID = uid("config:uitest:Release")
UITEST_TARGET_DEP_ID = uid("targetdep:uitest:app")
UITEST_CONTAINER_PROXY_ID = uid("proxy:uitest:app")
UITEST_FILE_REF_ID = uid("fileref:App/ILTimesheetUITests/ILTimesheetUITests.swift")
UITEST_BUILD_FILE_ID = uid("buildfile:App/ILTimesheetUITests/ILTimesheetUITests.swift")

SOURCES_PHASE_ID = uid("phase:sources")
FRAMEWORKS_PHASE_ID = uid("phase:frameworks")
RESOURCES_PHASE_ID = uid("phase:resources")

PROJ_CONFIG_LIST_ID = uid("configlist:project")
PROJ_DEBUG_CONFIG_ID = uid("config:project:Debug")
PROJ_RELEASE_CONFIG_ID = uid("config:project:Release")

TARGET_CONFIG_LIST_ID = uid("configlist:target")
TARGET_DEBUG_CONFIG_ID = uid("config:target:Debug")
TARGET_RELEASE_CONFIG_ID = uid("config:target:Release")

DEFAULT_XCCONFIG_REF_ID = uid("fileref:Config/Default.xcconfig")
INFO_PLIST_REF_ID = uid("fileref:App/ILTimesheet/Info.plist")
ASSETS_REF_ID = uid("fileref:App/ILTimesheet/Assets.xcassets")
ASSETS_BUILD_ID = uid("buildfile:Assets.xcassets")

LOCAL_PKG_REF_ID = uid("localpkg:Packages/ILTimesheetCore")
PKG_PRODUCT_DEP_ID = uid("pkgdep:ILTimesheetCore")
PKG_BUILD_FILE_ID = uid("buildfile:ILTimesheetCore")

build_files = []
file_refs = []
source_build_ids = []
app_group_children = [INFO_PLIST_REF_ID, ASSETS_REF_ID]

for rel_path, name in SWIFT_FILES:
    ref_id = uid(f"fileref:{rel_path}")
    bf_id = uid(f"buildfile:{rel_path}")
    file_refs.append(
        f'\t\t{ref_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel_path}"; sourceTree = SOURCE_ROOT; }};'
    )
    build_files.append(
        f'\t\t{bf_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref_id} /* {name} */; }};'
    )
    source_build_ids.append(f'\t\t\t\t{bf_id} /* {name} in Sources */,')
    app_group_children.append(ref_id)

# Assets, Info.plist, Default.xcconfig, App product
file_refs.append(
    f'\t\t{INFO_PLIST_REF_ID} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = "Info.plist"; path = "App/ILTimesheet/Info.plist"; sourceTree = SOURCE_ROOT; }};'
)
file_refs.append(
    f'\t\t{ASSETS_REF_ID} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = "Assets.xcassets"; path = "App/ILTimesheet/Assets.xcassets"; sourceTree = SOURCE_ROOT; }};'
)
file_refs.append(
    f'\t\t{DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = "Default.xcconfig"; path = "Config/Default.xcconfig"; sourceTree = SOURCE_ROOT; }};'
)
file_refs.append(
    f'\t\t{APP_PRODUCT_ID} /* ILTimesheet.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "ILTimesheet.app"; sourceTree = BUILT_PRODUCTS_DIR; }};'
)
file_refs.append(
    f'\t\t{UITEST_PRODUCT_ID} /* ILTimesheetUITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = "ILTimesheetUITests.xctest"; sourceTree = BUILT_PRODUCTS_DIR; }};'
)
file_refs.append(
    f'\t\t{UITEST_FILE_REF_ID} /* ILTimesheetUITests.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "ILTimesheetUITests.swift"; path = "App/ILTimesheetUITests/ILTimesheetUITests.swift"; sourceTree = SOURCE_ROOT; }};'
)

build_files.append(
    f'\t\t{UITEST_BUILD_FILE_ID} /* ILTimesheetUITests.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {UITEST_FILE_REF_ID} /* ILTimesheetUITests.swift */; }};'
)

build_files.append(
    f'\t\t{ASSETS_BUILD_ID} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {ASSETS_REF_ID} /* Assets.xcassets */; }};'
)
build_files.append(
    f'\t\t{PKG_BUILD_FILE_ID} /* ILTimesheetCore in Frameworks */ = {{isa = PBXBuildFile; productRef = {PKG_PRODUCT_DEP_ID} /* ILTimesheetCore */; }};'
)

app_group_entries = "\n".join(f"\t\t\t\t{cid}," for cid in app_group_children)

pbx = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
/* End PBXFileReference section */

/* Begin PBXContainerItemProxy section */
\t\t{UITEST_CONTAINER_PROXY_ID} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {PROJECT_ID} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {TARGET_ID};
\t\t\tremoteInfo = ILTimesheet;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{FRAMEWORKS_PHASE_ID} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{PKG_BUILD_FILE_ID} /* ILTimesheetCore in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{UITEST_FRAMEWORKS_PHASE_ID} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{MAIN_GROUP_ID} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{APP_GROUP_ID} /* App */,
\t\t\t\t{UITEST_GROUP_ID} /* ILTimesheetUITests */,
\t\t\t\t{CONFIG_GROUP_ID} /* Config */,
\t\t\t\t{PRODUCTS_GROUP_ID} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{APP_GROUP_ID} /* App */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{app_group_entries}
\t\t\t);
\t\t\tname = App;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{CONFIG_GROUP_ID} /* Config */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */,
\t\t\t);
\t\t\tname = Config;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{PRODUCTS_GROUP_ID} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{APP_PRODUCT_ID} /* ILTimesheet.app */,
\t\t\t\t{UITEST_PRODUCT_ID} /* ILTimesheetUITests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{UITEST_GROUP_ID} /* ILTimesheetUITests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{UITEST_FILE_REF_ID} /* ILTimesheetUITests.swift */,
\t\t\t);
\t\t\tname = ILTimesheetUITests;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{TARGET_ID} /* ILTimesheet */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {TARGET_CONFIG_LIST_ID} /* Build configuration list for PBXNativeTarget "ILTimesheet" */;
\t\t\tbuildPhases = (
\t\t\t\t{SOURCES_PHASE_ID} /* Sources */,
\t\t\t\t{FRAMEWORKS_PHASE_ID} /* Frameworks */,
\t\t\t\t{RESOURCES_PHASE_ID} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = ILTimesheet;
\t\t\tpackageProductDependencies = (
\t\t\t\t{PKG_PRODUCT_DEP_ID} /* ILTimesheetCore */,
\t\t\t);
\t\t\tproductName = ILTimesheet;
\t\t\tproductReference = {APP_PRODUCT_ID} /* ILTimesheet.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{UITEST_TARGET_ID} /* ILTimesheetUITests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {UITEST_CONFIG_LIST_ID} /* Build configuration list for PBXNativeTarget "ILTimesheetUITests" */;
\t\t\tbuildPhases = (
\t\t\t\t{UITEST_SOURCES_PHASE_ID} /* Sources */,
\t\t\t\t{UITEST_FRAMEWORKS_PHASE_ID} /* Frameworks */,
\t\t\t\t{UITEST_RESOURCES_PHASE_ID} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{UITEST_TARGET_DEP_ID} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = ILTimesheetUITests;
\t\t\tproductName = ILTimesheetUITests;
\t\t\tproductReference = {UITEST_PRODUCT_ID} /* ILTimesheetUITests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.ui-testing";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{PROJECT_ID} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1640;
\t\t\t\tLastUpgradeCheck = 1640;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{TARGET_ID} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.4;
\t\t\t\t\t}};
\t\t\t\t\t{UITEST_TARGET_ID} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.4;
\t\t\t\t\t\tTestTargetID = {TARGET_ID};
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {PROJ_CONFIG_LIST_ID} /* Build configuration list for PBXProject "ILTimesheet" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = vi;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\tvi,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {MAIN_GROUP_ID};
\t\t\tpackageReferences = (
\t\t\t\t{LOCAL_PKG_REF_ID} /* XCLocalSwiftPackageReference "Packages/ILTimesheetCore" */,
\t\t\t);
\t\t\tproductRefGroup = {PRODUCTS_GROUP_ID} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{TARGET_ID} /* ILTimesheet */,
\t\t\t\t{UITEST_TARGET_ID} /* ILTimesheetUITests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{RESOURCES_PHASE_ID} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ASSETS_BUILD_ID} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{UITEST_RESOURCES_PHASE_ID} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{SOURCES_PHASE_ID} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{UITEST_SOURCES_PHASE_ID} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{UITEST_BUILD_FILE_ID} /* ILTimesheetUITests.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{UITEST_TARGET_DEP_ID} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {TARGET_ID} /* ILTimesheet */;
\t\t\ttargetProxy = {UITEST_CONTAINER_PROXY_ID} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{PROJ_DEBUG_CONFIG_ID} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{PROJ_RELEASE_CONFIG_ID} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tENABLE_NS_ASSERTIONS = NO;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-O";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tVALIDATE_PRODUCT = YES;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{TARGET_DEBUG_CONFIG_ID} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = App/ILTimesheet/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.dtadptvl.iltimesheet;
\t\t\t\tPRODUCT_NAME = ILTimesheet;
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{TARGET_RELEASE_CONFIG_ID} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {DEFAULT_XCCONFIG_REF_ID} /* Default.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = App/ILTimesheet/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.dtadptvl.iltimesheet;
\t\t\t\tPRODUCT_NAME = ILTimesheet;
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{UITEST_DEBUG_CONFIG_ID} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.dtadptvl.iltimesheet.uitests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = NO;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t\tTEST_TARGET_NAME = ILTimesheet;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{UITEST_RELEASE_CONFIG_ID} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.dtadptvl.iltimesheet.uitests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = NO;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t\tTEST_TARGET_NAME = ILTimesheet;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{PROJ_CONFIG_LIST_ID} /* Build configuration list for PBXProject "ILTimesheet" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{PROJ_DEBUG_CONFIG_ID} /* Debug */,
\t\t\t\t{PROJ_RELEASE_CONFIG_ID} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{TARGET_CONFIG_LIST_ID} /* Build configuration list for PBXNativeTarget "ILTimesheet" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{TARGET_DEBUG_CONFIG_ID} /* Debug */,
\t\t\t\t{TARGET_RELEASE_CONFIG_ID} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{UITEST_CONFIG_LIST_ID} /* Build configuration list for PBXNativeTarget "ILTimesheetUITests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{UITEST_DEBUG_CONFIG_ID} /* Debug */,
\t\t\t\t{UITEST_RELEASE_CONFIG_ID} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
\t\t{LOCAL_PKG_REF_ID} /* XCLocalSwiftPackageReference "Packages/ILTimesheetCore" */ = {{
\t\t\tisa = XCLocalSwiftPackageReference;
\t\t\trelativePath = Packages/ILTimesheetCore;
\t\t}};
/* End XCLocalSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
\t\t{PKG_PRODUCT_DEP_ID} /* ILTimesheetCore */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {LOCAL_PKG_REF_ID} /* XCLocalSwiftPackageReference "Packages/ILTimesheetCore" */;
\t\t\tproductName = ILTimesheetCore;
\t\t}};
/* End XCSwiftPackageProductDependency section */
\t}};
\trootObject = {PROJECT_ID} /* Project object */;
}}
"""

PROJ_DIR.mkdir(parents=True, exist_ok=True)
PBXPROJ.write_text(pbx, encoding="utf-8")

# Shared scheme so xcodebuild works out of the box from CLI
SCHEMES_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"
SCHEMES_DIR.mkdir(parents=True, exist_ok=True)
scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1640" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{TARGET_ID}" BuildableName = "ILTimesheet.app" BlueprintName = "ILTimesheet" ReferencedContainer = "container:ILTimesheet.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{UITEST_TARGET_ID}" BuildableName = "ILTimesheetUITests.xctest" BlueprintName = "ILTimesheetUITests" ReferencedContainer = "container:ILTimesheet.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{TARGET_ID}" BuildableName = "ILTimesheet.app" BlueprintName = "ILTimesheet" ReferencedContainer = "container:ILTimesheet.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
(SCHEMES_DIR / "ILTimesheet.xcscheme").write_text(scheme_xml, encoding="utf-8")
print(f"Generated {PBXPROJ} and shared scheme.")
