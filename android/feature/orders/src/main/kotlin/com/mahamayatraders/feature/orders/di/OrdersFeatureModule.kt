package com.mahamayatraders.feature.orders.di

import com.mahamayatraders.core.common.AppResult
import com.mahamayatraders.core.common.SessionScopedStore
import com.mahamayatraders.feature.catalog.FavoritesStore
import com.mahamayatraders.feature.orders.CartCountStore
import com.mahamayatraders.feature.orders.CommerceRepository
import com.mahamayatraders.feature.orders.NetworkCommerceRepository
import com.mahamayatraders.feature.orders.NetworkQuickOrderRepository
import com.mahamayatraders.feature.orders.QuickOrderRepository
import com.mahamayatraders.feature.orders.NetworkSavedCartsRepository
import com.mahamayatraders.feature.orders.SavedCartsRepository
import com.mahamayatraders.feature.orders.FavoriteToggler
import com.mahamayatraders.feature.orders.NetworkRetailerOrderActionsRepository
import com.mahamayatraders.feature.orders.RetailerOrderActionsRepository
import dagger.Binds
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import dagger.multibindings.IntoSet
import javax.inject.Singleton

@Module
@InstallIn(SingletonComponent::class)
abstract class OrdersFeatureModule {
  @Binds
  @Singleton
  abstract fun bindCommerceRepository(impl: NetworkCommerceRepository): CommerceRepository

  // QuickOrderViewModel asks for the interface; NetworkQuickOrderRepository is
  // itself @Inject-constructible, but only this binding makes it answerable.
  @Binds
  @Singleton
  abstract fun bindQuickOrderRepository(impl: NetworkQuickOrderRepository): QuickOrderRepository

  @Binds
  @Singleton
  abstract fun bindSavedCartsRepository(impl: NetworkSavedCartsRepository): SavedCartsRepository

  @Binds
  @Singleton
  abstract fun bindOrderActionsRepository(impl: NetworkRetailerOrderActionsRepository): RetailerOrderActionsRepository

  /** The cart badge count is the signed-in account's cart, so it goes with the session. */
  @Binds
  @IntoSet
  abstract fun bindCartCountSessionScoped(impl: CartCountStore): SessionScopedStore
}

/**
 * Binds the cart's favourites write to the ONE favourites store.
 *
 * A `@Provides` rather than a `@Binds` because `FavoritesStore` (which owns
 * favourite state for the whole app) does not implement the seam
 * `:feature:orders` asks for — adapting it here keeps the dependency direction
 * one-way and leaves exactly one owner of "is this product saved".
 */
@Module
@InstallIn(SingletonComponent::class)
object OrdersFavoritesModule {
  @Provides
  @Singleton
  fun provideFavoriteToggler(store: FavoritesStore): FavoriteToggler = object : FavoriteToggler {
    override suspend fun toggle(productId: String): AppResult<Boolean> = store.toggle(productId)
  }
}
