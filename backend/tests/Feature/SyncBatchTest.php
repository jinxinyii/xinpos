<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class SyncBatchTest extends TestCase
{
    use RefreshDatabase;

    public function test_an_owner_can_submit_an_idempotent_sync_batch(): void
    {
        $registration = $this->postJson('/api/auth/register', [
            'name' => 'Owner',
            'email' => 'owner@example.test',
            'password' => 'correct-horse-battery-staple',
            'device_name' => 'xinPOS test device',
            'business_name' => 'Test Store',
        ])->assertCreated();

        $token = $registration->json('token');
        $businessId = $registration->json('business.id');
        $this->postJson('/api/auth/login', [
            'email' => 'owner@example.test',
            'password' => 'correct-horse-battery-staple',
            'device_name' => 'second xinPOS test device',
        ])->assertOk()
            ->assertJsonPath('business.id', $businessId);
        $change = [
            'id' => 'ab2b0f8a-238a-49c0-8423-34d42d17e992',
            'entityType' => 'product',
            'entityId' => 'a9fae8ad-afdb-49dc-98ce-29d7ef6a4f22',
            'operation' => 'upsert',
            'createdAt' => 1795860000000,
            'payload' => [
                'businessId' => $businessId,
                'name' => 'Iced tea',
                'sku' => 'TEA-001',
                'costPriceCentavos' => 1000,
                'sellingPriceCentavos' => 1500,
                'reorderLevel' => 0,
                'trackInventory' => true,
                'isActive' => true,
            ],
        ];

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$change]])
            ->assertOk()
            ->assertJsonPath('acceptedIds.0', $change['id']);

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$change]])
            ->assertOk();

        $this->assertDatabaseCount('sync_changes', 1);
        $this->assertDatabaseHas('products', [
            'id' => $change['entityId'],
            'business_id' => $businessId,
            'sku' => 'TEA-001',
        ]);
        $this->withToken($token)
            ->getJson("/api/sync/changes?business_id={$businessId}")
            ->assertOk()
            ->assertJsonPath('changes.0.id', $change['id'])
            ->assertJsonPath('changes.0.payload.name', 'Iced tea');

        $sale = [
            'id' => '5aa7f6a3-e9c9-4d1c-b02a-84588756dd6b',
            'entityType' => 'sale',
            'entityId' => 'd41b6ec8-d1db-4658-b9fb-05d3c4ee6be7',
            'operation' => 'create',
            'createdAt' => 1795860001000,
            'payload' => [
                'businessId' => $businessId,
                'receiptNumber' => 'XPOS-TEST-001',
                'status' => 'completed',
                'subtotalCentavos' => 3000,
                'discountCentavos' => 0,
                'totalCentavos' => 3000,
                'soldAt' => 1795860001000,
                'createdAt' => 1795860001000,
                'updatedAt' => 1795860001000,
                'items' => [[
                    'id' => 'eeb1654e-801e-4b57-9e3b-7e2a1cd8a046',
                    'productId' => $change['entityId'],
                    'productName' => 'Iced tea',
                    'sku' => 'TEA-001',
                    'quantity' => 2,
                    'unitPriceCentavos' => 1500,
                    'unitCostCentavos' => 1000,
                    'lineTotalCentavos' => 3000,
                ]],
                'payment' => [
                    'id' => '471218cf-0e18-41ae-8ea3-388811d6e271',
                    'method' => 'cash',
                    'amountCentavos' => 3000,
                    'amountTenderedCentavos' => 3000,
                    'paidAt' => 1795860001000,
                ],
                'inventoryMovements' => [[
                    'id' => 'd06e7e55-cd17-4957-b09e-8898501423fd',
                    'productId' => $change['entityId'],
                    'productNameSnapshot' => 'Iced tea',
                    'movementType' => 'sale',
                    'quantityDelta' => -2,
                    'referenceType' => 'sale',
                    'referenceId' => 'd41b6ec8-d1db-4658-b9fb-05d3c4ee6be7',
                    'createdAt' => 1795860001000,
                ]],
            ],
        ];
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$sale]])
            ->assertOk()
            ->assertJsonPath('acceptedIds.0', $sale['id']);
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$sale]])
            ->assertOk();

        $this->assertDatabaseHas('sales', ['id' => $sale['entityId'], 'business_id' => $businessId]);
        $this->assertDatabaseCount('sale_items', 1);
        $this->assertDatabaseCount('payments', 1);
        $this->assertDatabaseHas('inventory_movements', ['id' => $sale['payload']['inventoryMovements'][0]['id']]);
    }
    public function test_inventory_movements_reject_cross_business_products_and_invalid_directions(): void
    {
        [$token, $businessId] = $this->registerOwner('inventory-owner@example.test');
        $secondBusinessId = 'c9d86f9a-8b5a-4f15-a05b-39c8a8c7c001';
        $secondProductId = 'b9d86f9a-8b5a-4f15-a05b-39c8a8c7c002';
        $sameBusinessProductId = 'a9d86f9a-8b5a-4f15-a05b-39c8a8c7c003';
        $now = now();

        DB::table('businesses')->insert([
            'id' => $secondBusinessId,
            'owner_id' => DB::table('businesses')->where('id', $businessId)->value('owner_id'),
            'name' => 'Second Store',
            'created_at' => $now,
            'updated_at' => $now,
        ]);
        foreach ([[$secondProductId, $secondBusinessId], [$sameBusinessProductId, $businessId]] as [$productId, $productBusinessId]) {
            DB::table('products')->insert([
                'id' => $productId,
                'business_id' => $productBusinessId,
                'name' => 'Test Product',
                'sku' => $productId,
                'cost_price_centavos' => 500,
                'selling_price_centavos' => 1500,
                'reorder_level' => 0,
                'track_inventory' => true,
                'is_active' => true,
                'created_at' => $now,
                'updated_at' => $now,
            ]);
        }

        $crossBusinessMovement = [
            'id' => '0b2b0f8a-238a-49c0-8423-34d42d17e901',
            'entityType' => 'inventory_movement',
            'entityId' => '0c2b0f8a-238a-49c0-8423-34d42d17e902',
            'operation' => 'create',
            'payload' => [
                'businessId' => $businessId,
                'productId' => $secondProductId,
                'productNameSnapshot' => 'Test Product',
                'movementType' => 'stock_in',
                'quantityDelta' => 5,
                'createdAt' => 1795860000000,
            ],
        ];
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$crossBusinessMovement]])
            ->assertUnprocessable();

        $invalidDirection = $crossBusinessMovement;
        $invalidDirection['id'] = '1b2b0f8a-238a-49c0-8423-34d42d17e903';
        $invalidDirection['entityId'] = '1c2b0f8a-238a-49c0-8423-34d42d17e904';
        $invalidDirection['payload']['productId'] = $sameBusinessProductId;
        $invalidDirection['payload']['quantityDelta'] = -5;
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$invalidDirection]])
            ->assertUnprocessable();

        $this->assertDatabaseCount('inventory_movements', 0);
        $this->assertDatabaseCount('sync_changes', 0);
    }

    public function test_sale_items_cannot_reference_products_from_another_business(): void
    {
        [$token, $businessId] = $this->registerOwner('sale-owner@example.test');
        $secondBusinessId = 'd9d86f9a-8b5a-4f15-a05b-39c8a8c7c011';
        $secondProductId = 'e9d86f9a-8b5a-4f15-a05b-39c8a8c7c012';
        $now = now();

        DB::table('businesses')->insert([
            'id' => $secondBusinessId,
            'owner_id' => DB::table('businesses')->where('id', $businessId)->value('owner_id'),
            'name' => 'Second Store',
            'created_at' => $now,
            'updated_at' => $now,
        ]);
        DB::table('products')->insert([
            'id' => $secondProductId,
            'business_id' => $secondBusinessId,
            'name' => 'Private Product',
            'sku' => 'PRIVATE-001',
            'cost_price_centavos' => 500,
            'selling_price_centavos' => 1500,
            'reorder_level' => 0,
            'track_inventory' => true,
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $sale = [
            'id' => '2b2b0f8a-238a-49c0-8423-34d42d17e905',
            'entityType' => 'sale',
            'entityId' => '2c2b0f8a-238a-49c0-8423-34d42d17e906',
            'operation' => 'create',
            'payload' => [
                'businessId' => $businessId,
                'receiptNumber' => 'XPOS-CROSS-BUSINESS-001',
                'status' => 'completed',
                'subtotalCentavos' => 1500,
                'discountCentavos' => 0,
                'totalCentavos' => 1500,
                'soldAt' => 1795860000000,
                'items' => [[
                    'id' => '3b2b0f8a-238a-49c0-8423-34d42d17e907',
                    'productId' => $secondProductId,
                    'productName' => 'Private Product',
                    'quantity' => 1,
                    'unitPriceCentavos' => 1500,
                    'unitCostCentavos' => 500,
                    'lineTotalCentavos' => 1500,
                ]],
                'payment' => [
                    'id' => '4b2b0f8a-238a-49c0-8423-34d42d17e908',
                    'method' => 'cash',
                    'amountCentavos' => 1500,
                    'paidAt' => 1795860000000,
                ],
            ],
        ];

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$sale]])
            ->assertUnprocessable();

        $this->assertDatabaseCount('sales', 0);
        $this->assertDatabaseCount('sale_items', 0);
        $this->assertDatabaseCount('payments', 0);
        $this->assertDatabaseCount('sync_changes', 0);
    }

    public function test_inventory_movement_history_is_immutable_when_an_id_is_reused(): void
    {
        [$token, $businessId] = $this->registerOwner('movement-owner@example.test');
        $productId = 'f9d86f9a-8b5a-4f15-a05b-39c8a8c7c021';
        $now = now();
        DB::table('products')->insert([
            'id' => $productId,
            'business_id' => $businessId,
            'name' => 'Test Product',
            'sku' => 'MOVE-001',
            'cost_price_centavos' => 500,
            'selling_price_centavos' => 1500,
            'reorder_level' => 0,
            'track_inventory' => true,
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $movement = [
            'id' => '5b2b0f8a-238a-49c0-8423-34d42d17e909',
            'entityType' => 'inventory_movement',
            'entityId' => '5c2b0f8a-238a-49c0-8423-34d42d17e910',
            'operation' => 'create',
            'payload' => [
                'businessId' => $businessId,
                'productId' => $productId,
                'productNameSnapshot' => 'Test Product',
                'movementType' => 'stock_in',
                'quantityDelta' => 5,
                'createdAt' => 1795860000000,
            ],
        ];
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$movement]])
            ->assertOk();

        $conflictingReplay = $movement;
        $conflictingReplay['id'] = '6b2b0f8a-238a-49c0-8423-34d42d17e911';
        $conflictingReplay['payload']['quantityDelta'] = 8;
        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$conflictingReplay]])
            ->assertUnprocessable();

        $this->assertDatabaseCount('inventory_movements', 1);
        $this->assertDatabaseHas('inventory_movements', [
            'id' => $movement['entityId'],
            'quantity_delta' => 5,
        ]);
    }


    public function test_inventory_reconciliation_aggregates_movements_from_multiple_devices_and_flags_negative_stock(): void
    {
        [$token, $businessId] = $this->registerOwner('reconciliation-owner@example.test');
        $productId = '7b2b0f8a-238a-49c0-8423-34d42d17e921';
        $now = now();

        DB::table('products')->insert([
            'id' => $productId,
            'business_id' => $businessId,
            'name' => 'Shared Product',
            'sku' => 'SHARED-001',
            'cost_price_centavos' => 500,
            'selling_price_centavos' => 1500,
            'reorder_level' => 0,
            'track_inventory' => true,
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        DB::table('inventory_movements')->insert([
            [
                'id' => '8b2b0f8a-238a-49c0-8423-34d42d17e922',
                'business_id' => $businessId,
                'product_id' => $productId,
                'product_name_snapshot' => 'Shared Product',
                'movement_type' => 'opening_stock',
                'quantity_delta' => 10,
                'occurred_at' => $now,
                'created_at' => $now,
                'updated_at' => $now,
            ],
            [
                'id' => '9b2b0f8a-238a-49c0-8423-34d42d17e923',
                'business_id' => $businessId,
                'product_id' => $productId,
                'product_name_snapshot' => 'Shared Product',
                'movement_type' => 'sale',
                'quantity_delta' => -7,
                'occurred_at' => $now,
                'created_at' => $now,
                'updated_at' => $now,
            ],
            [
                'id' => 'ab2b0f8a-238a-49c0-8423-34d42d17e924',
                'business_id' => $businessId,
                'product_id' => $productId,
                'product_name_snapshot' => 'Shared Product',
                'movement_type' => 'sale',
                'quantity_delta' => -5,
                'occurred_at' => $now,
                'created_at' => $now,
                'updated_at' => $now,
            ],
        ]);

        $this->withToken($token)
            ->getJson("/api/sync/inventory-reconciliation?business_id={$businessId}")
            ->assertOk()
            ->assertJsonPath('items.0.productId', $productId)
            ->assertJsonPath('items.0.onHandQuantity', -2)
            ->assertJsonPath('items.0.deficitQuantity', 2)
            ->assertJsonPath('items.0.status', 'negative_stock');

        DB::table('inventory_movements')->insert([
            'id' => 'bb2b0f8a-238a-49c0-8423-34d42d17e925',
            'business_id' => $businessId,
            'product_id' => $productId,
            'product_name_snapshot' => 'Shared Product',
            'movement_type' => 'stock_in',
            'quantity_delta' => 4,
            'occurred_at' => $now,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $this->withToken($token)
            ->getJson("/api/sync/inventory-reconciliation?business_id={$businessId}")
            ->assertOk()
            ->assertJsonPath('items.0.onHandQuantity', 2)
            ->assertJsonPath('items.0.deficitQuantity', 0)
            ->assertJsonPath('items.0.status', 'clear');
    }

    public function test_inventory_reconciliation_returns_zero_for_empty_tracked_stock_and_omits_untracked_products(): void
    {
        [$token, $businessId] = $this->registerOwner('reconciliation-empty-owner@example.test');
        $now = now();
        $trackedProductId = 'cb2b0f8a-238a-49c0-8423-34d42d17e931';
        $untrackedProductId = 'db2b0f8a-238a-49c0-8423-34d42d17e932';

        DB::table('products')->insert([
            [
                'id' => $trackedProductId,
                'business_id' => $businessId,
                'name' => 'Tracked Product',
                'sku' => 'TRACKED-001',
                'cost_price_centavos' => 500,
                'selling_price_centavos' => 1500,
                'reorder_level' => 0,
                'track_inventory' => true,
                'is_active' => true,
                'created_at' => $now,
                'updated_at' => $now,
            ],
            [
                'id' => $untrackedProductId,
                'business_id' => $businessId,
                'name' => 'Untracked Service',
                'sku' => 'SERVICE-001',
                'cost_price_centavos' => 500,
                'selling_price_centavos' => 1500,
                'reorder_level' => 0,
                'track_inventory' => false,
                'is_active' => true,
                'created_at' => $now,
                'updated_at' => $now,
            ],
        ]);

        DB::table('inventory_movements')->insert([
            'id' => 'eb2b0f8a-238a-49c0-8423-34d42d17e933',
            'business_id' => $businessId,
            'product_id' => $untrackedProductId,
            'product_name_snapshot' => 'Untracked Service',
            'movement_type' => 'stock_in',
            'quantity_delta' => 99,
            'occurred_at' => $now,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $this->withToken($token)
            ->getJson("/api/sync/inventory-reconciliation?business_id={$businessId}")
            ->assertOk()
            ->assertJsonCount(1, 'items')
            ->assertJsonPath('items.0.productId', $trackedProductId)
            ->assertJsonPath('items.0.onHandQuantity', 0)
            ->assertJsonPath('items.0.deficitQuantity', 0)
            ->assertJsonPath('items.0.status', 'clear');
    }

    public function test_inventory_reconciliation_cannot_read_another_owners_business(): void
    {
        [$ownerToken] = $this->registerOwner('reconciliation-owner-one@example.test');
        [, $otherBusinessId] = $this->registerOwner('reconciliation-owner-two@example.test');

        $this->withToken($ownerToken)
            ->getJson("/api/sync/inventory-reconciliation?business_id={$otherBusinessId}")
            ->assertNotFound();
    }


    public function test_product_updates_can_explicitly_clear_nullable_fields(): void
    {
        [$token, $businessId] = $this->registerOwner('nullable-fields-owner@example.test');
        $categoryId = 'cc2b0f8a-238a-49c0-8423-34d42d17e941';
        $productId = 'dc2b0f8a-238a-49c0-8423-34d42d17e942';
        $now = now();

        DB::table('categories')->insert([
            'id' => $categoryId,
            'business_id' => $businessId,
            'name' => 'Beverages',
            'description' => 'Cold drinks',
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);
        DB::table('products')->insert([
            'id' => $productId,
            'business_id' => $businessId,
            'category_id' => $categoryId,
            'name' => 'Iced Tea',
            'sku' => 'TEA-001',
            'description' => 'Original description',
            'cost_price_centavos' => 500,
            'selling_price_centavos' => 1500,
            'reorder_level' => 0,
            'track_inventory' => true,
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $categoryChange = [
            'id' => 'ac2b0f8a-238a-49c0-8423-34d42d17e940',
            'entityType' => 'category',
            'entityId' => $categoryId,
            'operation' => 'upsert',
            'payload' => [
                'businessId' => $businessId,
                'description' => null,
            ],
        ];
        $change = [
            'id' => 'ec2b0f8a-238a-49c0-8423-34d42d17e943',
            'entityType' => 'product',
            'entityId' => $productId,
            'operation' => 'upsert',
            'payload' => [
                'businessId' => $businessId,
                'categoryId' => null,
                'sku' => null,
                'description' => null,
            ],
        ];

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$categoryChange, $change]])
            ->assertOk();

        $this->assertDatabaseHas('categories', [
            'id' => $categoryId,
            'business_id' => $businessId,
            'description' => null,
        ]);
        $this->assertDatabaseHas('products', [
            'id' => $productId,
            'business_id' => $businessId,
            'category_id' => null,
            'sku' => null,
            'description' => null,
        ]);
    }

    public function test_product_sync_rejects_a_category_from_another_business(): void
    {
        [$token, $businessId] = $this->registerOwner('category-isolation-owner@example.test');
        $secondBusinessId = 'fc2b0f8a-238a-49c0-8423-34d42d17e944';
        $categoryId = '0d2b0f8a-238a-49c0-8423-34d42d17e945';
        $now = now();

        DB::table('businesses')->insert([
            'id' => $secondBusinessId,
            'owner_id' => DB::table('businesses')->where('id', $businessId)->value('owner_id'),
            'name' => 'Second Store',
            'created_at' => $now,
            'updated_at' => $now,
        ]);
        DB::table('categories')->insert([
            'id' => $categoryId,
            'business_id' => $secondBusinessId,
            'name' => 'Private Category',
            'is_active' => true,
            'created_at' => $now,
            'updated_at' => $now,
        ]);

        $change = [
            'id' => '1d2b0f8a-238a-49c0-8423-34d42d17e946',
            'entityType' => 'product',
            'entityId' => '2d2b0f8a-238a-49c0-8423-34d42d17e947',
            'operation' => 'upsert',
            'payload' => [
                'businessId' => $businessId,
                'categoryId' => $categoryId,
                'name' => 'Invalid Product',
                'costPriceCentavos' => 500,
                'sellingPriceCentavos' => 1500,
            ],
        ];

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$change]])
            ->assertUnprocessable();

        $this->assertDatabaseMissing('products', ['id' => $change['entityId']]);
        $this->assertDatabaseCount('sync_changes', 0);
    }

    public function test_sync_batch_rejects_unsupported_delete_operations(): void
    {
        [$token, $businessId] = $this->registerOwner('delete-operation-owner@example.test');
        $change = [
            'id' => '3d2b0f8a-238a-49c0-8423-34d42d17e948',
            'entityType' => 'product',
            'entityId' => '4d2b0f8a-238a-49c0-8423-34d42d17e949',
            'operation' => 'delete',
            'payload' => ['businessId' => $businessId],
        ];

        $this->withToken($token)
            ->postJson('/api/sync/batch', ['changes' => [$change]])
            ->assertUnprocessable()
            ->assertJsonValidationErrors(['changes.0.operation']);

        $this->assertDatabaseCount('sync_changes', 0);
    }

    /** @return array{string, string} */
    private function registerOwner(string $email): array
    {
        $registration = $this->postJson('/api/auth/register', [
            'name' => 'Owner',
            'email' => $email,
            'password' => 'correct-horse-battery-staple',
            'device_name' => 'xinPOS test device',
            'business_name' => 'Test Store',
        ])->assertCreated();

        return [$registration->json('token'), $registration->json('business.id')];
    }

}
