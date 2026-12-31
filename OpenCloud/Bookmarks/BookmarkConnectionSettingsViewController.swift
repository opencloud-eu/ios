//
//  BookmarkConnectionSettingsViewController.swift
//  OpenCloud
//
//  Copyright © 2026 OpenCloud GmbH. All rights reserved.
//

/*
 * Copyright (C) 2026, OpenCloud GmbH.
 *
 * This code is covered by the GNU Public License Version 3.
 *
 * For distribution utilizing Apple mechanisms please see https://opencloud.eu/contribute/iOS-license-exception/
 * You should have received a copy of this license along with this program. If not, see <http://www.gnu.org/licenses/gpl-3.0.en.html>.
 *
 */

import UIKit
import UniformTypeIdentifiers
import OpenCloudSDK
import OpenCloudUI
import OpenCloudAppShared

class BookmarkConnectionSettingsViewController: StaticTableViewController {

	private let bookmark: OCBookmark
	private var clientCertificateSection: StaticTableViewSection?

	init(bookmark: OCBookmark) {
		self.bookmark = bookmark
		super.init(style: .insetGrouped)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()

		navigationItem.title = OCLocalizedString("Connection", nil)

		addSection(makeCustomHTTPHeaderSection())

		let clientCertificateSection = StaticTableViewSection(headerTitle: OCLocalizedString("Client Certificate", nil),
		                                                      footerTitle: OCLocalizedString("Used to authenticate to servers and reverse proxies that require a client certificate (mTLS).", nil),
		                                                      identifier: "section-client-certificate",
		                                                      rows: makeClientCertificateRows())
		self.clientCertificateSection = clientCertificateSection
		addSection(clientCertificateSection)
	}

	private func makeCustomHTTPHeaderSection() -> StaticTableViewSection {
		let keyPairs: [(OCBookmarkUserInfoKey, OCBookmarkUserInfoKey)] = [
			(.customHTTPHeaderName, .customHTTPHeaderValue),
			(.customHTTPHeaderName2, .customHTTPHeaderValue2),
			(.customHTTPHeaderName3, .customHTTPHeaderValue3)
		]

		var rows: [StaticTableViewRow] = []

		for (index, keyPair) in keyPairs.enumerated() {
			let number = index + 1
			let (nameKey, valueKey) = keyPair

			rows.append(StaticTableViewRow(textFieldWithAction: { [weak self] (_, sender, action) in
				guard let self, let textField = sender as? UITextField, action == .changed else { return }
				self.setUserInfo(textField.text, for: nameKey)
			}, placeholder: String(format: OCLocalizedString("Header %d name", nil), number),
			   value: (bookmark.userInfo[nameKey] as? String) ?? "",
			   autocorrectionType: .no,
			   identifier: "custom-http-header-name-\(number)"))

			rows.append(StaticTableViewRow(textFieldWithAction: { [weak self] (_, sender, action) in
				guard let self, let textField = sender as? UITextField, action == .changed else { return }
				self.setUserInfo(textField.text, for: valueKey)
			}, placeholder: String(format: OCLocalizedString("Header %d value", nil), number),
			   value: (bookmark.userInfo[valueKey] as? String) ?? "",
			   autocorrectionType: .no,
			   identifier: "custom-http-header-value-\(number)"))
		}

		return StaticTableViewSection(headerTitle: OCLocalizedString("Custom HTTP Header", nil),
		                              footerTitle: OCLocalizedString("Attached to every request for this account. Useful for reverse-proxy authentication.", nil),
		                              identifier: "section-custom-http-header",
		                              rows: rows)
	}

	// MARK: - Client certificate
	private func updateClientCertificateSection() {
		guard let clientCertificateSection else { return }

		clientCertificateSection.remove(rows: clientCertificateSection.rows)
		clientCertificateSection.add(rows: makeClientCertificateRows())
	}

	private func makeClientCertificateRows() -> [StaticTableViewRow] {
		guard let clientCertificate = bookmark.clientCertificate else {
			return [
				StaticTableViewRow(rowWithAction: { [weak self] (_, _) in
					self?.pickClientCertificate()
				}, title: OCLocalizedString("Import certificate (.p12)…", nil), accessoryType: .disclosureIndicator, identifier: "client-certificate-import")
			]
		}

		let certificate = clientCertificate.certificate

		return [
			StaticTableViewRow(subtitleRowWithAction: nil, title: certificate.commonName ?? OCLocalizedString("Client Certificate", nil), subtitle: validityDescription(for: certificate), identifier: "client-certificate-details"),

			StaticTableViewRow(buttonWithAction: { [weak self] (_, _) in
				self?.pickClientCertificate()
			}, title: OCLocalizedString("Replace certificate…", nil), style: .plain, identifier: "client-certificate-replace"),

			StaticTableViewRow(buttonWithAction: { [weak self] (_, _) in
				self?.bookmark.clientCertificate = nil
				self?.updateClientCertificateSection()
			}, title: OCLocalizedString("Remove certificate", nil), style: .destructive, identifier: "client-certificate-remove")
		]
	}

	private func validityDescription(for certificate: OCCertificate) -> String? {
		// Dates are provided in OpenSSL's format, f.ex. "Nov 16 21:29:52 2027 GMT"
		let parser = DateFormatter()
		parser.locale = Locale(identifier: "en_US_POSIX")
		parser.dateFormat = "MMM d HH:mm:ss yyyy zzz"

		guard let validUntil = (try? certificate.metaData())?[.validUntilKey] as? String,
		      let expirationDate = parser.date(from: validUntil.replacingOccurrences(of: "  ", with: " ")) else {
			return nil
		}

		let format = (expirationDate < Date()) ? OCLocalizedString("Expired on %@", nil) : OCLocalizedString("Valid until %@", nil)

		return String(format: format, DateFormatter.localizedString(from: expirationDate, dateStyle: .medium, timeStyle: .none))
	}

	private func pickClientCertificate() {
		let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [.pkcs12], asCopy: true)
		documentPicker.delegate = self

		present(documentPicker, animated: true)
	}

	private func requestPassphrase(for pkcs12Data: Data) {
		let alert = ThemedAlertController(title: OCLocalizedString("Client Certificate", nil), message: OCLocalizedString("Enter the password for the certificate.", nil), preferredStyle: .alert)

		alert.addTextField { textField in
			textField.isSecureTextEntry = true
			textField.placeholder = OCLocalizedString("Password", nil)
		}

		alert.addAction(UIAlertAction(title: OCLocalizedString("Cancel", nil), style: .cancel))
		alert.addAction(UIAlertAction(title: OCLocalizedString("Import", nil), style: .default) { [weak self, weak alert] _ in
			self?.importClientCertificate(from: pkcs12Data, passphrase: alert?.textFields?.first?.text ?? "")
		})

		present(alert, animated: true)
	}

	private func importClientCertificate(from pkcs12Data: Data, passphrase: String) {
		OnBackgroundQueue { // Decryption can take a moment
			let result = Result { try OCClientCertificate(pkcs12Data: pkcs12Data, passphrase: passphrase) }

			OnMainThread {
				switch result {
					case .success(let clientCertificate):
						self.bookmark.clientCertificate = clientCertificate
						self.updateClientCertificateSection()

					case .failure(let error):
						let isPassphraseIncorrect = (error as NSError).isOCError(withCode: .clientCertificatePassphraseIncorrect)

						self.presentImportError(error, retry: isPassphraseIncorrect ? { [weak self] in
							self?.requestPassphrase(for: pkcs12Data)
						} : nil)
				}
			}
		}
	}

	private func presentImportError(_ error: Error, retry: (() -> Void)? = nil) {
		let alert = ThemedAlertController(title: OCLocalizedString("Import failed", nil), message: error.localizedDescription, preferredStyle: .alert)

		alert.addAction(UIAlertAction(title: OCLocalizedString("OK", nil), style: .cancel) { _ in
			retry?()
		})

		present(alert, animated: true)
	}

	private func setUserInfo(_ value: String?, for key: OCBookmarkUserInfoKey) {
		if let value, !value.isEmpty {
			bookmark.userInfo[key] = value as NSString
		} else {
			bookmark.userInfo.removeObject(forKey: key)
		}
	}
}

// MARK: - UIDocumentPickerDelegate
extension BookmarkConnectionSettingsViewController: UIDocumentPickerDelegate {
	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		guard let url = urls.first else { return }

		// The picker provides a copy of the file, which contains a private key: don't leave it behind
		defer { try? FileManager.default.removeItem(at: url) }

		do {
			let pkcs12Data = try Data(contentsOf: url)

			OnMainThread { // Wait for document picker to be dismissed
				self.requestPassphrase(for: pkcs12Data)
			}
		} catch {
			OnMainThread {
				self.presentImportError(error)
			}
		}
	}
}
