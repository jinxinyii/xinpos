<?php

namespace App\Services;

use App\Models\Business;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

class SyncChangeApplier
{
    /** @param array<string, mixed> $change */
    public function apply(Business $business, array $change): void
    {
        if (! in_array($change['operation'] ?? null, ['create', 'upsert'], true)) {
            throw ValidationException::withMessages(['changes' => ['Unsupported sync operation.']]);
        }
        $payload = $change['payload'];

        match ($change['entityType']) {
            'category' => $this->applyCategory($business, $change['entityId'], $payload),
            'product' => $this->applyProduct($business, $change['entityId'], $payload),
            'inventory_movement' => $this->applyInventoryMovement($business, $change['entityId'], $payload),
            'sale' => $this->applySale($business, $change['entityId'], $payload),
            default => throw ValidationException::withMessages([
                'changes' => ["Unsupported entity type: {$change['entityType']}"],
            ]),
        };
    }

    /** @param array<string, mixed> $payload */
    private function applyCategory(Business $business, string $id, array $payload): void
    {
        $existing = DB::table('categories')->where('id', $id)->where('business_id', $business->id)->first();
        if ($existing === null && ! isset($payload['name'])) {
            throw ValidationException::withMessages(['changes' => ['New categories require a name.']]);
        }

        DB::table('categories')->updateOrInsert(
            ['id' => $id, 'business_id' => $business->id],
            [
                'name' => $payload['name'] ?? ($existing->name ?? null),
                'description' => array_key_exists('description', $payload)
                    ? $payload['description']
                    : ($existing->description ?? null),
                'is_active' => $payload['isActive'] ?? ($existing->is_active ?? true),
                'updated_at' => now(),
                'created_at' => now(),
            ],
        );
    }

    /** @param array<string, mixed> $payload */
    private function applyProduct(Business $business, string $id, array $payload): void
    {
        $existing = DB::table('products')->where('id', $id)->where('business_id', $business->id)->first();
        if ($existing === null && (! isset($payload['name'], $payload['costPriceCentavos'], $payload['sellingPriceCentavos']))) {
            throw ValidationException::withMessages(['changes' => ['New products require complete data.']]);
        }

        $categoryId = array_key_exists('categoryId', $payload)
            ? $payload['categoryId']
            : ($existing->category_id ?? null);
        if ($categoryId !== null) {
            $category = DB::table('categories')
                ->where('id', $categoryId)
                ->where('business_id', $business->id)
                ->first();
            if ($category === null) {
                throw ValidationException::withMessages(['changes' => ['Product category was not found in this business.']]);
            }
        }

        DB::table('products')->updateOrInsert(
            ['id' => $id, 'business_id' => $business->id],
            [
                'category_id' => $categoryId,
                'name' => $payload['name'] ?? ($existing->name ?? null),
                'sku' => array_key_exists('sku', $payload)
                    ? $payload['sku']
                    : ($existing->sku ?? null),
                'description' => array_key_exists('description', $payload)
                    ? $payload['description']
                    : ($existing->description ?? null),
                'cost_price_centavos' => $payload['costPriceCentavos'] ?? $existing->cost_price_centavos,
                'selling_price_centavos' => $payload['sellingPriceCentavos'] ?? $existing->selling_price_centavos,
                'reorder_level' => $payload['reorderLevel'] ?? ($existing->reorder_level ?? 0),
                'track_inventory' => $payload['trackInventory'] ?? ($existing->track_inventory ?? true),
                'is_active' => $payload['isActive'] ?? ($existing->is_active ?? true),
                'updated_at' => now(),
                'created_at' => now(),
            ],
        );
    }

    /** @param array<string, mixed> $payload */
    private function applyInventoryMovement(Business $business, string $id, array $payload): void
    {
        if (! isset($payload['productId'], $payload['movementType'], $payload['quantityDelta']) || ! is_int($payload['quantityDelta']) || $payload['quantityDelta'] === 0) {
            throw ValidationException::withMessages(['changes' => ['Inventory movements require a product, movement type, and non-zero integer quantity.']]);
        }
        $validDirection = match ($payload['movementType']) {
            'opening_stock', 'stock_in' => $payload['quantityDelta'] > 0,
            'stock_out', 'sale' => $payload['quantityDelta'] < 0,
            'stock_adjustment' => true,
            default => false,
        };
        if (! $validDirection) {
            throw ValidationException::withMessages(['changes' => ['Inventory movement type and quantity direction are invalid.']]);
        }
        $product = DB::table('products')
            ->where('id', $payload['productId'])
            ->where('business_id', $business->id)
            ->first();
        if ($product === null) {
            throw ValidationException::withMessages(['changes' => ['Inventory movement product was not found.']]);
        }

        $movement = [
            'product_id' => $payload['productId'],
            'product_name_snapshot' => $payload['productNameSnapshot'] ?? $product->name,
            'movement_type' => $payload['movementType'],
            'quantity_delta' => $payload['quantityDelta'],
            'reference_type' => $payload['referenceType'] ?? null,
            'reference_id' => $payload['referenceId'] ?? null,
            'note' => $payload['note'] ?? null,
            'occurred_at' => Carbon::createFromTimestampMs($payload['createdAt'] ?? now()->valueOf()),
        ];
        $existing = DB::table('inventory_movements')->where('id', $id)->first();
        if ($existing !== null) {
            $sameMovement = $existing->business_id === $business->id
                && $existing->product_id === $movement['product_id']
                && $existing->product_name_snapshot === $movement['product_name_snapshot']
                && $existing->movement_type === $movement['movement_type']
                && (int) $existing->quantity_delta === $movement['quantity_delta']
                && $existing->reference_type === $movement['reference_type']
                && $existing->reference_id === $movement['reference_id']
                && $existing->note === $movement['note']
                && Carbon::parse($existing->occurred_at)->equalTo($movement['occurred_at']);
            if ($sameMovement) {
                return;
            }
            throw ValidationException::withMessages(['changes' => ['Inventory movement ID conflicts with an existing history record.']]);
        }
        DB::table('inventory_movements')->insert([
            'id' => $id,
            'business_id' => $business->id,
            ...$movement,
            'updated_at' => now(),
            'created_at' => now(),
        ]);
    }

    /** @param array<string, mixed> $payload */
    private function applySale(Business $business, string $id, array $payload): void
    {
        if (! isset($payload['receiptNumber'], $payload['subtotalCentavos'], $payload['totalCentavos'], $payload['soldAt'], $payload['items'], $payload['payment'])) {
            throw ValidationException::withMessages(['changes' => ['Sales require a receipt, totals, items, and payment.']]);
        }

        $existingSale = DB::table('sales')->where('id', $id)->first();
        if ($existingSale !== null && $existingSale->business_id !== $business->id) {
            throw ValidationException::withMessages(['changes' => ['Sale ID belongs to another business.']]);
        }
        DB::table('sales')->updateOrInsert(
            ['id' => $id, 'business_id' => $business->id],
            [
                'receipt_number' => $payload['receiptNumber'],
                'status' => $payload['status'] ?? 'completed',
                'subtotal_centavos' => $payload['subtotalCentavos'],
                'discount_centavos' => $payload['discountCentavos'] ?? 0,
                'total_centavos' => $payload['totalCentavos'],
                'sold_at' => Carbon::createFromTimestampMs($payload['soldAt']),
                'updated_at' => now(),
                'created_at' => now(),
            ],
        );
        foreach ($payload['items'] as $item) {
            if (! is_array($item) || ! isset($item['id'], $item['productName'], $item['quantity'], $item['unitPriceCentavos'], $item['unitCostCentavos'], $item['lineTotalCentavos'])) {
                throw ValidationException::withMessages(['changes' => ['A sale item is incomplete.']]);
            }
            if (isset($item['productId'])) {
                $product = DB::table('products')
                    ->where('id', $item['productId'])
                    ->where('business_id', $business->id)
                    ->first();
                if ($product === null) {
                    throw ValidationException::withMessages(['changes' => ['A sale item references a product outside this business.']]);
                }
            }
            $existingItem = DB::table('sale_items')
                ->join('sales', 'sales.id', '=', 'sale_items.sale_id')
                ->where('sale_items.id', $item['id'])
                ->select('sale_items.sale_id', 'sales.business_id')
                ->first();
            if ($existingItem !== null && ($existingItem->sale_id !== $id || $existingItem->business_id !== $business->id)) {
                throw ValidationException::withMessages(['changes' => ['Sale item ID belongs to another sale or business.']]);
            }
            DB::table('sale_items')->updateOrInsert(
                ['id' => $item['id']],
                [
                    'sale_id' => $id,
                    'product_id' => $item['productId'] ?? null,
                    'product_name' => $item['productName'],
                    'sku' => $item['sku'] ?? null,
                    'quantity' => $item['quantity'],
                    'unit_price_centavos' => $item['unitPriceCentavos'],
                    'unit_cost_centavos' => $item['unitCostCentavos'],
                    'line_total_centavos' => $item['lineTotalCentavos'],
                    'updated_at' => now(),
                    'created_at' => now(),
                ],
            );
        }
        $payment = $payload['payment'];
        if (! is_array($payment) || ! isset($payment['id'], $payment['method'], $payment['amountCentavos'], $payment['paidAt'])) {
            throw ValidationException::withMessages(['changes' => ['A sale payment is incomplete.']]);
        }
        $existingPayment = DB::table('payments')
            ->join('sales', 'sales.id', '=', 'payments.sale_id')
            ->where('payments.id', $payment['id'])
            ->select('payments.sale_id', 'sales.business_id')
            ->first();
        if ($existingPayment !== null && ($existingPayment->sale_id !== $id || $existingPayment->business_id !== $business->id)) {
            throw ValidationException::withMessages(['changes' => ['Payment ID belongs to another sale or business.']]);
        }
        DB::table('payments')->updateOrInsert(
            ['id' => $payment['id']],
            [
                'sale_id' => $id,
                'method' => $payment['method'],
                'amount_centavos' => $payment['amountCentavos'],
                'amount_tendered_centavos' => $payment['amountTenderedCentavos'] ?? null,
                'reference_number' => $payment['referenceNumber'] ?? null,
                'paid_at' => Carbon::createFromTimestampMs($payment['paidAt']),
                'updated_at' => now(),
                'created_at' => now(),
            ],
        );
        foreach ($payload['inventoryMovements'] ?? [] as $movement) {
            if (! is_array($movement) || ! isset($movement['id'], $movement['productId'], $movement['movementType'], $movement['quantityDelta'], $movement['createdAt'])) {
                throw ValidationException::withMessages(['changes' => ['A sale inventory movement is incomplete.']]);
            }
            if ($movement['movementType'] !== 'sale'
                || ($movement['referenceType'] ?? null) !== 'sale'
                || ($movement['referenceId'] ?? null) !== $id
                || ! is_int($movement['quantityDelta'])
                || $movement['quantityDelta'] >= 0) {
                throw ValidationException::withMessages(['changes' => ['A sale inventory movement must reference its sale and reduce stock.']]);
            }
            $this->applyInventoryMovement($business, $movement['id'], $movement);
        }
    }
}
