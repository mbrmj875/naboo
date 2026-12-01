/**
 * قائمة ملء الدليل (ش4): كل جيل × محرك من أرشيف car_catalog.ts.
 * تُملأ عبر assistant-learn (op: seed_cars) بمفتاح CRON_SECRET، 4 سيارات لكل نداء.
 */
import type { CarQuery } from './car_spec.ts';
import { seedList } from './car_catalog.ts';

export const SEED_CARS: CarQuery[] = seedList();
export const SEED_PER_CALL = 4;
export const SEED_PARTS = Math.ceil(SEED_CARS.length / SEED_PER_CALL);
