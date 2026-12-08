//
//  AccountControllerSpacesViewController.swift
//  OpenCloudAppShared
//
//  Created by Felix Schwarz on 29.11.22.
//  Copyright © 2022 ownCloud GmbH. All rights reserved.
//

/*
 * Copyright (C) 2022, ownCloud GmbH.
 *
 * This code is covered by the GNU Public License Version 3.
 *
 * For distribution utilizing Apple mechanisms please see https://opencloud.eu/contribute/iOS-license-exception/
 * You should have received a copy of this license along with this program. If not, see <http://www.gnu.org/licenses/gpl-3.0.en.html>.
 *
 */

import UIKit
import OpenCloudSDK
import OpenCloudApp

class AccountControllerSpacesViewController: CollectionViewController, ViewControllerPusher {
	var spacesSection: CollectionViewSection
	var noSpacesCondition: DataSourceCondition?

	init(with context: ClientContext) {
		let gridContext = ClientContext(with: context)

		gridContext.postInitializationModifier = { (owner, context) in
			context.viewControllerPusher = owner as? ViewControllerPusher
		}

		// Until the user picks a layout, choose one from the number of spaces
		let spaceCount = Self.numberOfSpaces(in: context.core?.projectDrivesDataSource)
		let initialListView = Self.savedListView ?? Self.automaticListView(for: spaceCount)

		spacesSection = CollectionViewSection(identifier: "spaces", dataSource: context.core?.projectDrivesDataSource, cellStyle: Self.cellStyle(for: .current, listView: initialListView), cellLayout: Self.cellLayout(for: .current, listView: initialListView))
		_actualListView = initialListView

		super.init(context: gridContext, sections: [ spacesSection ], useStackViewRoot: true, hierarchic: false)

		self.revoke(in: gridContext, when: [ .connectionClosed ])

		navigationItem.title = OCLocalizedString("Spaces", nil)

		if let projectDrivesDataSource = context.core?.projectDrivesDataSource {
			let noSpacesMessage = ComposedMessageView(elements: [
				.image(OCSymbol.icon(forSymbolName: "square.grid.2x2")!, size: CGSize(width: 64, height: 48), alignment: .centered),
				.title(OCLocalizedString("No spaces", nil), alignment: .centered)
			])

			noSpacesCondition = DataSourceCondition(.empty, with: projectDrivesDataSource, initial: true, action: { [weak self] condition in
				let coverView = (condition.fulfilled == true) ? noSpacesMessage : nil
				self?.setCoverView(coverView, layout: .top)
			})
		}

		updateSpaceManagementOptions() // initial update of space management options

		if Self.savedListView == nil, let projectDrivesDataSource = context.core?.projectDrivesDataSource {
			// Follow the number of spaces (f.ex. after the first login, or spaces added via web) until the user picks a layout
			automaticLayoutSubscription = projectDrivesDataSource.subscribe(updateHandler: { [weak self] subscription in
				let spaceCount = Int(subscription.snapshotResettingChangeTracking(true).numberOfItems)

				if Self.savedListView != nil {
					// User picked a layout (here or in another spaces view)
					subscription.terminate()
					self?.automaticLayoutSubscription = nil
				} else if spaceCount > 0 {
					self?.showListView(Self.automaticListView(for: spaceCount))
				}
			}, on: .main, trackDifferences: false, performInitialUpdate: false)
		}

		// Disable dragging of items, so keyboard control does
		// not include "Drag Item" in the accessibility actions
		// invoked with Tab + Z
		defer { // needed so dragInteractionEnabled.didSet is called despite being set in the initializer
			dragInteractionEnabled = false
		}
	}

	deinit {
		automaticLayoutSubscription?.terminate()
	}

	private var appliedLocationPickerLayout = false

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)

		// In the location picker, always show a list and no layout switch. Only known once the view controller has a parent.
		if !appliedLocationPickerLayout, presentedInLocationPicker {
			appliedLocationPickerLayout = true

			automaticLayoutSubscription?.terminate()
			automaticLayoutSubscription = nil

			navigationItem.navigationContent.remove(itemsWithIdentifier: "spaces-actions")
			showListView(true)
		}
	}

	var presentedInLocationPicker: Bool {
		var viewController: UIViewController? = self

		while viewController != nil {
			viewController = viewController?.parent
			if viewController is ClientLocationPickerViewController { return true }
		}

		return false
	}

	var manageSpacesWebURL: URL? {
		guard let serverURL = clientContext?.core?.bookmark.url, var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
			return nil
		}

		components.path = (components.path.hasSuffix("/") ? components.path : components.path + "/") + "files/spaces/projects" // Server URLs often have an empty path
		components.query = nil
		components.fragment = nil

		return components.url
	}

	func updateSpaceManagementOptions() {
		var menuItems: [UIMenuElement]

		let switchLayoutItem = UIDeferredMenuElement.uncached({ [weak self] completion in
			// List/Grid
			if let self {
				completion([
					UIAction(title: self.listView ? OCLocalizedString("Grid",nil) : OCLocalizedString("List", nil),
						 image: OCSymbol.icon(forSymbolName: self.listView ? "square.grid.2x2" : "list.bullet"),
						 handler: { _ in
							self.listView = !self.listView
						 })
				])
			}
		})

		menuItems = [
			// List/Grid
			switchLayoutItem
		]

		// Space management is done in the web UI for now
		if let manageSpacesURL = manageSpacesWebURL {
			menuItems.append(UIAction(title: OCLocalizedString("Manage spaces (web)", nil), image: OCSymbol.icon(forSymbolName: "safari"), handler: { _ in
				OCAuthenticationBrowserSessionCustomScheme.open(manageSpacesURL) // calls UIApplication.shared.open where available
			}))
		}

		if menuItems.count > 0 {
			let spaceActionsButton = UIBarButtonItem(image: UIImage(named: "more-dots"), style: .plain, target: nil, action: nil)
			spaceActionsButton.accessibilityIdentifier = "client.space-actions"
			spaceActionsButton.accessibilityLabel = OCLocalizedString("Space Actions", nil)
			spaceActionsButton.menu = UIMenu(title: "", children: menuItems)
			navigationItem.navigationContent.add(items: [NavigationContentItem(identifier: "spaces-actions", area: .right, priority: .high, position: .leading, items: [spaceActionsButton])])
		} else {
			navigationItem.navigationContent.remove(itemsWithIdentifier: "spaces-actions")
		}
	}

	static var listView: Bool {
		set {
			OCAppIdentity.shared.userDefaults?.set(newValue ? "list" : "grid", forKey: "spaces-view")
		}
		get {
			return OCAppIdentity.shared.userDefaults?.string(forKey: "spaces-view") == "list"
		}
	}

	// MARK: - Automatic layout
	// "spaces-view" is only written once the user picks a layout. Until then, spaces are shown as
	// a list if there are more than fit comfortably as cards, and as a grid otherwise.
	static let automaticListViewMinimumSpaceCount = 4

	static var savedListView: Bool? {
		switch OCAppIdentity.shared.userDefaults?.string(forKey: "spaces-view") {
			case "list": return true
			case "grid": return false
			default: return nil
		}
	}

	static func automaticListView(for spaceCount: Int) -> Bool {
		return spaceCount >= automaticListViewMinimumSpaceCount
	}

	static func numberOfSpaces(in dataSource: OCDataSource?) -> Int {
		// OCDataSource.numberOfItems is not maintained, but a new subscription starts with the current items
		guard let subscription = dataSource?.subscribe(updateHandler: { _ in }, on: nil, trackDifferences: false, performInitialUpdate: false) else {
			return 0
		}
		let spaceCount = Int(subscription.snapshotResettingChangeTracking(true).numberOfItems)
		subscription.terminate()
		return spaceCount
	}

	private var automaticLayoutSubscription: OCDataSourceSubscription?

	/// Switches the layout of this view controller only, without saving it as the user's choice
	func showListView(_ listView: Bool) {
		guard listView != _actualListView else { return }

		_actualListView = listView
		spacesSection.cellStyle = Self.cellStyle(for: .current, listView: listView)
		spacesSection.cellLayout = Self.cellLayout(for: traitCollection, listView: listView)
	}

	private var _actualListView: Bool
	var listView: Bool {
		get {
			return _actualListView
		}

		set {
			_actualListView = newValue
			Self.listView = newValue
			OnMainThread {
				self.spacesSection.cellStyle = Self.cellStyle(for: .current, listView:newValue)
				self.spacesSection.cellLayout = Self.cellLayout(for: .current, listView:newValue)
			}
		}
	}

	static func cellStyle(for traitCollection: UITraitCollection, listView: Bool) -> CollectionViewCellStyle {
		if listView {
			return .init(with: .tableCell)
		}
		return .init(with: .gridCell)
	}

	static func cellLayout(for traitCollection: UITraitCollection, listView: Bool) -> CollectionViewSection.CellLayout {
		if listView {
			return .list(appearance: .plain, contentInsets: NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
		}

		return .fillingGrid(minimumWidth: 260, maximumWidth: 300, computeHeight: { width in
			return floor(width * 9 / 16)
		}, cellSpacing: NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10), sectionInsets: NSDirectionalEdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5), center: true)
	}

	override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
		super.traitCollectionDidChange(previousTraitCollection)

		OnMainThread {
			self.spacesSection.cellLayout = Self.cellLayout(for: self.traitCollection, listView: self.listView)
		}
	}

	required public init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func pushViewController(context: ClientContext?, provider: (ClientContext) -> UIViewController?, push: Bool, animated: Bool) -> UIViewController? {
		var viewController: UIViewController?

		if let context {
			viewController = provider(context)
		}

		if push, let viewController {
			navigationController?.pushViewController(viewController, animated: animated)
		}

		return viewController
	}
}
