//
//  Hotd0gShim.h
//  hotd0g
//
//  Created by Simon Münch on 7/24/26.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#ifndef Hotd0gShim_h
#define Hotd0gShim_h

#import <Foundation/Foundation.h>

void hd_set_logger(void (^log)(NSString *line));
void hd_forget_connection(void);

// Read one of this process's code-signing entitlements (private SecTask API via dlsym).
NSString *hd_entitlement_value(NSString *key);

NSDictionary *hd_connect(void);
NSDictionary *hd_grant(NSString *path);         // the bug: resolve a caller bookmark -> scope

NSDictionary *hd_status(NSString *path);
NSDictionary *hd_list(NSString *path);
NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes);

NSDictionary *hd_identity(void);

NSDictionary *hd_fid_grant(NSString *path);     // LocalStorage route, fid=<inode>
NSDictionary *hd_photos_grant(NSString *path);  // PhotosFileProvider route, relative traversal

// Local test helpers (added for Wallet recon; not part of upstream PoC)
NSDictionary *hd_write_file(NSString *path, NSData *data);
NSDictionary *hd_remove(NSString *path);
NSDictionary *hd_wallet_recon(void);
NSDictionary *hd_wallet_write_probe(void);
NSDictionary *hd_wallet_flash_card(NSString *cardID, NSData *png2x, NSData *png3x, NSData *pdf);
NSDictionary *hd_wallet_restore_card(NSString *cardID);
NSDictionary *hd_wallet_restore_snapshot(NSString *cardID, NSString *snapshot);
// Restore an arbitrary backup directory (optionally one of its snapshots) into a
// currently-present card, then associate that backup with the target card.
NSDictionary *hd_wallet_restore_backup_to_card(NSString *backupSafeID, NSString *snapshot,
                                               NSString *targetCardID);

// App-facing Wallet helpers (CardFace Studio)
NSDictionary *hd_wallet_list_cards(void);
NSDictionary *hd_wallet_preview(NSString *cardID, BOOL highQuality);
NSDictionary *hd_wallet_backup_info(NSString *cardID);
NSDictionary *hd_wallet_art_info(NSString *cardID);

#endif /* Hotd0gShim_h */
