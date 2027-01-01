@_spi(WinRTInternal) @_spi(WinRTImplements) import WindowsFoundation
@_spi(WinRTInternal) @_spi(WinRTImplements) import WinUI

/// An `Application` that can use all of WinUI's own controls. They come from a library that asks the
/// application for the types in its markup, so without this a `TreeView` or an `InfoBar` stops the app.
open class XamlApplication: Application, IXamlMetadataProvider {
    private lazy var controls = XamlControlsXamlMetaDataProvider()

    override public init() { super.init() }

    /// Called one time, when the app starts. Make and show the first window here.
    open func launched() {}

    @_spi(WinRTImplements)
    override public func onLaunched(_ args: LaunchActivatedEventArgs?) {
        resources.mergedDictionaries.append(XamlControlsResources())
        launched()
    }

    public func getXamlType(_ type: TypeName) throws -> IXamlType! { try controls.getXamlType(type) }
    public func getXamlType(_ fullName: String) throws -> IXamlType! { try controls.getXamlType(fullName) }

    override open func queryInterface(_ iid: WindowsFoundation.IID) -> IUnknownRef? {
        guard iid == __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper.IID else { return super.queryInterface(iid) }
        return __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper(self)?.queryInterface(iid)
    }
}
